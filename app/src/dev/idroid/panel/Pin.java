// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.panel;

/**
 * S20/Exynos 990 build (tracks tiann/iDroid#1961): the Mongoose-M5 cores (CPU 6-7)
 * fault ikernel's guests and fwprep when they run on them. Pin the native helpers
 * to the safe cores 0-5; every child they spawn inherits the mask.
 */
final class Pin {
    private static final String TASKSET = "/system/bin/taskset";
    private static final String MASK = "3f";

    private Pin() { }

    /** Prepends taskset to a command list in place, when taskset exists. */
    static java.util.List<String> wrap(java.util.List<String> cmd) {
        if (!new java.io.File(TASKSET).exists()) return cmd;
        cmd.add(0, TASKSET);
        cmd.add(1, MASK);
        return cmd;
    }

    /** Prepends taskset to varargs arguments. */
    static String[] wrap(String... cmd) {
        if (!new java.io.File(TASKSET).exists()) return cmd;
        String[] out = new String[cmd.length + 2];
        out[0] = TASKSET;
        out[1] = MASK;
        System.arraycopy(cmd, 0, out, 2, cmd.length);
        return out;
    }
}