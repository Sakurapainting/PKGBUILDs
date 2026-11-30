#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Compile the actual SC8886S trial logic with simulated register and NTC I/O."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def section(source, start, end):
    begin = source.index(start)
    return source[begin:source.index(end, begin)]


def main(driver):
    source = Path(driver).read_text()
    parameters = section(source, "static atomic_t trial_claimed", "enum sc8886_trial_state")
    assert "static bool charge_trial;" in parameters
    assert "module_param(charge_trial, bool, 0444);" in parameters
    assert "module_param(charge_trial_seconds, uint, 0444);" in parameters
    prefix = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#define BIT(n) (1U << (n))
#define GENMASK(h,l) (((~0U) >> (31-(h))) & ((~0U) << (l)))
#define FIELD_GET(mask, val) (((val) & (mask)) >> __builtin_ctz(mask))
#define msecs_to_jiffies(n) (n)
#define time_after_eq(a,b) ((a) >= (b))
#define ATOMIC_INIT(n) (n)
#define module_param(...)
#define MODULE_PARM_DESC(...)
#define dev_info(...) ((void)0)
#define dev_err(...) ((void)0)
typedef int atomic_t;
static int atomic_xchg(atomic_t *var, int value) { int old = *var; *var = value; return old; }
struct device { int unused; };
struct iio_channel { int unused; };
struct power_supply_battery_info { int constant_charge_voltage_max_uv; };
static int ntc_mv, bad_reg, bad_write;
static unsigned long jiffies, read_delay_ms;
static bool z96a, fail_ntc, wrong_wdt;
static int nr_writes;
static unsigned int history[512];
struct regmap { unsigned int regs[256]; };
static int regmap_read(struct regmap *m, unsigned int reg, unsigned int *v) {
    if ((int)reg == bad_reg) return -5;
    jiffies += read_delay_ms;
    *v = m->regs[reg];
    return 0;
}
static int regmap_write_bits(struct regmap *m, unsigned int reg, unsigned int mask, unsigned int v) {
    assert(nr_writes < (int)(sizeof(history)/sizeof(history[0])));
    history[nr_writes++] = (reg << 16) | v;
    if ((int)reg == bad_write) return -5;
    if (reg || !wrong_wdt) m->regs[reg] = (m->regs[reg] & ~mask) | v;
    return 0;
}
#define regmap_update_bits regmap_write_bits
static bool of_machine_is_compatible(const char *s) { return z96a && !strcmp(s, "sunniwell,z96a-typec"); }
static int iio_read_channel_processed(struct iio_channel *ntc, int *v) {
    (void)ntc;
    *v = ntc_mv;
    return fail_ntc ? -5 : 0;
}
'''
    defines = section(source, "#define SC8886_CHARGE_OPTION0", "static atomic_t trial_claimed")
    decls = "\n".join(line for line in source.splitlines() if re.match(
        r"\s*(struct (regmap|device|iio_channel|power_supply_battery_info) \*|"
        r"(?:enum sc8886_trial_state )trial;|(?:unsigned |int )(?:int |long )?"
        r"(?:trial_samples|trial_start|trial_end|raw_status|status|status_error|adc_error|input_adc_error|"
        r"input_voltage_uv|input_current_ua|voltage|current_ua);)", line
    ) and line.startswith("\t") and not line.startswith("\t\t"))
    # Declare only the driver's own members, not unrelated function-local variables.
    members = section(source, "struct sc8886_monitor {", "static bool sc8886_writeable_reg")
    decls = "\n".join(dict.fromkeys(line for line in decls.splitlines() if line in members))
    transfer = section(source, "static bool sc8886_writeable_reg", "static const struct regmap_config")
    logic = section(source, "static bool sc8886_trial_sample_ok", "static void sc8886_trial_disarm")
    checks = r'''
static struct regmap map;
static struct power_supply_battery_info info = { 8404000 };
static struct sc8886_monitor m;
static void setup(void) {
    memset(&map, 0, sizeof(map));
    memset(&m, 0, sizeof(m));
    m.trial = sc8886_trial_requested() ? SC8886_TRIAL_PENDING : SC8886_TRIAL_OFF;
    m.regmap = &map; m.info = &info;
    m.status = m.raw_status = SC8886_AC_PRESENT;
    m.input_voltage_uv = 15040000; m.input_current_ua = 400000; m.voltage = 6400000;
    map.regs[SC8886_CHIP_ID] = SC8886S_EXPECTED_ID;
    map.regs[SC8886_CHARGE_OPTION0] = SC8886_REQUIRED_OPTIONS | BIT(14) | BIT(7);
    map.regs[SC8886_CHARGE_VOLTAGE] = 8400;
    trial_claimed = 0; jiffies = read_delay_ms = 0; ntc_mv = 850; nr_writes = 0;
    bad_reg = bad_write = -1; fail_ntc = wrong_wdt = false;
}
static void start(void) {
    for (int i = 0; i < 3; i++) { sc8886_trial_poll(&m); jiffies += 1000; }
}
static void blocked(void) {
    start(); assert(!nr_writes && m.trial == SC8886_TRIAL_DONE);
}
static void running(void) {
    start(); assert(nr_writes == 2 && m.trial == SC8886_TRIAL_ACTIVE);
    assert(history[0] == SC8886_WDT_5S);
    assert(history[1] == ((SC8886_CHARGE_CURRENT << 16) | SC8886_TRIAL_CURRENT));
    assert((map.regs[0] & (SC8886_REQUIRED_OPTIONS | BIT(7))) == (SC8886_REQUIRED_OPTIONS | BIT(7)));
}
static void stopped(void) {
    sc8886_trial_poll(&m);
    assert(m.trial == SC8886_TRIAL_DONE && !map.regs[SC8886_CHARGE_CURRENT]);
    int writes = nr_writes;
    sc8886_trial_poll(&m); assert(nr_writes == writes);
}
static void test_longer(unsigned int duration) {
    charge_trial_seconds = duration;
    setup(); running(); assert(m.trial_end - m.trial_start == duration * 1000UL);
    m.current_ua = 128000;
    for (; jiffies < m.trial_end; jiffies += 1000) {
        sc8886_trial_poll(&m);
        assert(m.trial == SC8886_TRIAL_ACTIVE && history[nr_writes - 1] == history[1]);
    }
    assert(nr_writes == (int)duration + 1);
    stopped(); assert(nr_writes == (int)duration + 2);
    setup(); running();
    jiffies = m.trial_start + 4999; sc8886_trial_poll(&m); assert(nr_writes == 3);
    jiffies++; stopped(); assert(nr_writes == 4);
    setup(); running(); m.current_ua = 128000; jiffies = m.trial_end - 2; read_delay_ms = 1;
    stopped(); assert(nr_writes == 3); /* No refresh when reads cross the deadline. */
    setup(); running(); m.current_ua = 128000; jiffies = m.trial_end - 1000;
    m.input_current_ua = 550000; stopped(); assert(nr_writes == 3);
    setup(); running(); m.current_ua = 128000; jiffies = m.trial_end - 1000;
    ntc_mv = 662; stopped(); assert(nr_writes == 3);
    setup(); running(); m.current_ua = 128000; jiffies = m.trial_end - 1000;
    m.status = 0; stopped(); assert(nr_writes == 3);
    setup(); running(); m.current_ua = 128000; jiffies = m.trial_end - 1000;
    map.regs[SC8886_CHARGE_OPTION0] &= ~SC8886_WDT_MASK;
    stopped(); assert(nr_writes == 3);
}
int main(void) {
    assert(!charge_trial && charge_trial_seconds == 20 && sc8886_writeable_reg(NULL, SC8886_ADC_OPTION));
    assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
    z96a = true; charge_trial_seconds = 300;
    assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
    setup(); start(); assert(!nr_writes && m.trial == SC8886_TRIAL_OFF);
    z96a = false; charge_trial_seconds = 20;
    charge_trial = true;
    assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
    setup(); start(); assert(!nr_writes && m.trial == SC8886_TRIAL_OFF);
    z96a = true;
    assert(sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
    assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_VOLTAGE));
    for (unsigned int i = 0; i <= 301; i++) {
        if (i == 20 || i == 120 || i == 300) continue;
        charge_trial_seconds = i;
        assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
        assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_OPTION0));
        setup(); start(); assert(!nr_writes && m.trial == SC8886_TRIAL_OFF);
    }
    charge_trial_seconds = ~0U;
    assert(!sc8886_writeable_reg(NULL, SC8886_CHARGE_CURRENT));
    setup(); start(); assert(!nr_writes && m.trial == SC8886_TRIAL_OFF);
    charge_trial_seconds = 20;
    setup(); m.trial = SC8886_TRIAL_OFF; start(); assert(!nr_writes);
    setup(); ntc_mv = 662; blocked();
    setup(); ntc_mv = 1197; blocked();
    setup(); fail_ntc = true; blocked();
    setup(); m.status = 0; blocked();
    setup(); m.input_voltage_uv = 5000000; blocked();
    setup(); m.input_current_ua = 550000; blocked();
    setup(); m.voltage = 6900000; blocked();
    setup(); m.adc_error = -5; blocked();
    setup(); m.raw_status |= BIT(4); blocked();
    setup(); map.regs[SC8886_CHARGE_VOLTAGE] = 8408; blocked();
    setup(); map.regs[SC8886_CHARGE_CURRENT] = 64; blocked();
    setup(); map.regs[0] &= ~BIT(1); blocked();
    setup(); map.regs[SC8886_CHIP_ID] = 0x6602; blocked();
    setup(); trial_claimed = 1; blocked();
    setup(); wrong_wdt = true; start(); assert(nr_writes == 1 && m.trial == SC8886_TRIAL_DONE);
    setup(); running(); sc8886_trial_poll(&m); assert(nr_writes == 3 && history[1] == history[2]);
    assert(m.trial_end - m.trial_start == 20000);
    jiffies = m.trial_end; stopped();
    setup(); running(); m.status = 0; stopped();
    setup(); running(); bad_reg = SC8886_CHARGE_OPTION0; stopped();
    setup(); running(); m.input_adc_error = -5; stopped();
    setup(); running(); ntc_mv = 1500; stopped();
    setup(); running(); m.current_ua = 320000; stopped();
    setup(); running(); map.regs[SC8886_CHARGE_CURRENT] = 0; stopped();
    setup(); running(); sc8886_trial_stop(&m, "suspend"); stopped();
    setup(); running(); bad_write = SC8886_CHARGE_CURRENT; m.status = 0; sc8886_trial_poll(&m);
    assert(m.trial == SC8886_TRIAL_DONE && (map.regs[0] & SC8886_WDT_MASK) == SC8886_WDT_5S);
    assert(nr_writes == 3); sc8886_trial_poll(&m); assert(nr_writes == 3);
    test_longer(120);
    test_longer(300);
    puts("SC8886S charge guards, watchdog, 20/120/300 s expiry and stop tests passed");
}
'''
    enum = section(source, "enum sc8886_trial_state {", "struct sc8886_monitor {")
    model = f"struct sc8886_monitor {{\n{decls}\n}};\n"
    with tempfile.TemporaryDirectory() as work:
        test = Path(work) / "test.c"
        test.write_text(prefix + defines + parameters + enum + model + transfer + logic + checks)
        binary = Path(work) / "test"
        subprocess.run([os.environ.get("CC", "cc"), "-Wall", "-Wextra", "-Werror",
                        "-Wno-unused-parameter", "-std=c11", str(test), "-o", str(binary)], check=True)
        subprocess.run([binary], check=True)


if __name__ == "__main__":
    main(sys.argv[1])
