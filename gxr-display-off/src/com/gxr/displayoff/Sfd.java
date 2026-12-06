package com.gxr.displayoff;

import android.os.IBinder;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.lang.reflect.Method;

/**
 * gxr-display-off v2 - SurfaceFlinger display power-mode helper ("sfd").
 *
 * Sets the power mode of every physical display through SurfaceFlinger:
 * OFF (0) = screens dark, headset stays awake; NORMAL (2) = screens on.
 * This is the same call DisplayManager makes on a sleep / wake, so the panels
 * go through the driver's own power path (no raw panel commands).
 *
 * Daemon mode (no argument): reads one command per line on stdin,
 *     "<seq> off" | "<seq> on" | "<seq> ping"
 * runs them strictly one at a time and answers on stdout:
 *     "R <seq> ok <ms> <displays>" or "R <seq> fail <reason>"
 * EOF on stdin ends the helper.
 *
 * One-shot mode: argument "on" or "off" (used by the supervisor when the
 * watcher is gone); prints one "R 0 ..." line.
 *
 * Display ids and tokens are looked up again for every call, so a
 * SurfaceFlinger restart needs no helper restart.
 *
 * Exit: the process kills itself (SIGKILL) instead of returning, because a
 * normal app_process exit crashes in a libutils destructor on this build
 * (harmless, but every crash writes a tombstone).
 *
 * ASCII only. Reflection only, so it compiles against the public android.jar.
 */
public final class Sfd {

    static final int POWER_MODE_OFF = 0;
    static final int POWER_MODE_NORMAL = 2;

    static Method mSet;   // SurfaceControl.setDisplayPowerMode(IBinder,int)
    static Method mIds;   // physical display ids (SurfaceControl on A13, DisplayControl on A14)
    static Method mTok;   // physical display token by id

    public static void main(String[] args) {
        try {
            exemptHiddenApis();
            resolve();
            if (args != null && args.length > 0) {
                String r = run(args[0]);
                out("R 0 " + r);
            } else {
                daemon();
            }
        } catch (Throwable t) {
            out("R 0 fail fatal " + oneLine(t));
        }
        System.out.flush();
        android.os.Process.killProcess(android.os.Process.myPid());
    }

    static void daemon() throws Exception {
        out("READY " + (mSet != null) + " " + (mIds != null) + " " + (mTok != null));
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        String line;
        while ((line = in.readLine()) != null) {
            line = line.trim();
            if (line.length() == 0) continue;
            int sp = line.indexOf(' ');
            if (sp <= 0) { out("R ? fail bad-command"); continue; }
            String seq = line.substring(0, sp);
            String cmd = line.substring(sp + 1).trim();
            String r;
            try {
                r = run(cmd);
            } catch (Throwable t) {
                r = "fail " + oneLine(t);
            }
            out("R " + seq + " " + r);
        }
    }

    /** Runs one command; returns "ok <ms> <n>" or "fail <reason>". */
    static String run(String cmd) {
        int mode;
        if ("off".equals(cmd)) mode = POWER_MODE_OFF;
        else if ("on".equals(cmd)) mode = POWER_MODE_NORMAL;
        else if ("ping".equals(cmd)) return "ok 0 " + count();
        else return "fail unknown-command";
        if (mSet == null) return "fail no-setDisplayPowerMode";
        long[] ids = ids();
        if (ids == null || ids.length == 0) return "fail no-display";
        long t0 = System.currentTimeMillis();
        int done = 0;
        StringBuilder err = new StringBuilder();
        for (long id : ids) {
            IBinder tok = token(id);
            if (tok == null) { err.append(" no-token-").append(id); continue; }
            try {
                mSet.invoke(null, tok, Integer.valueOf(mode));
                done++;
            } catch (Throwable t) {
                Throwable c = t.getCause() != null ? t.getCause() : t;
                err.append(' ').append(oneLine(c));
            }
        }
        long ms = System.currentTimeMillis() - t0;
        if (done == ids.length) return "ok " + ms + " " + done;
        return "fail " + done + "/" + ids.length + err;
    }

    static int count() {
        long[] ids = ids();
        return ids == null ? 0 : ids.length;
    }

    static void resolve() {
        Class<?> sfc = null;
        try { sfc = Class.forName("android.view.SurfaceControl"); } catch (Throwable ignored) {}
        if (sfc != null) {
            mSet = tryMethod(sfc, "setDisplayPowerMode", IBinder.class, int.class);
            mIds = tryMethod(sfc, "getPhysicalDisplayIds");
            mTok = tryMethod(sfc, "getPhysicalDisplayToken", long.class);
        }
        if (mIds != null && mTok != null) return;
        // Android 14: the id / token lookups moved to DisplayControl in
        // services.jar (loaded the way scrcpy does it).
        try {
            String cp = System.getenv("SYSTEMSERVERCLASSPATH");
            Class<?> clf = Class.forName("com.android.internal.os.ClassLoaderFactory");
            Method create = clf.getDeclaredMethod("createClassLoader",
                    String.class, String.class, String.class, ClassLoader.class,
                    int.class, boolean.class, String.class);
            ClassLoader cl = (ClassLoader) create.invoke(null, cp, null, null,
                    ClassLoader.getSystemClassLoader(), Integer.valueOf(0),
                    Boolean.TRUE, null);
            Class<?> dc = cl.loadClass("com.android.server.display.DisplayControl");
            Method load = Runtime.class.getDeclaredMethod("loadLibrary0",
                    Class.class, String.class);
            load.setAccessible(true);
            load.invoke(Runtime.getRuntime(), dc, "android_servers");
            Method ids = tryMethod(dc, "getPhysicalDisplayIds");
            Method tok = tryMethod(dc, "getPhysicalDisplayToken", long.class);
            if (ids != null && tok != null) { mIds = ids; mTok = tok; }
        } catch (Throwable t) {
            out("L DisplayControl unavailable: " + oneLine(t));
        }
    }

    static long[] ids() {
        if (mIds == null) return null;
        try { return (long[]) mIds.invoke(null); } catch (Throwable t) { return null; }
    }

    static IBinder token(long id) {
        if (mTok == null) return null;
        try { return (IBinder) mTok.invoke(null, Long.valueOf(id)); } catch (Throwable t) { return null; }
    }

    static Method tryMethod(Class<?> c, String name, Class<?>... params) {
        try { return c.getMethod(name, params); } catch (Throwable t) { return null; }
    }

    static void exemptHiddenApis() {
        try {
            Class<?> vm = Class.forName("dalvik.system.VMRuntime");
            Object rt = vm.getMethod("getRuntime").invoke(null);
            Method ex = vm.getMethod("setHiddenApiExemptions", String[].class);
            ex.invoke(rt, (Object) new String[] { "L" });
        } catch (Throwable ignored) {}
    }

    static String oneLine(Throwable t) {
        String s = String.valueOf(t);
        s = s.replace('\n', ' ').replace('\r', ' ');
        return s.length() > 160 ? s.substring(0, 160) : s;
    }

    static void out(String s) {
        System.out.println(s);
        System.out.flush();
    }
}
