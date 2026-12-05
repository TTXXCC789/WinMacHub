package com.local.winmachub;

import android.content.Context;
import android.content.SharedPreferences;
import java.security.MessageDigest;

public final class HubConfig {
    private static final String PREF = "winmachub_prefs";
    public static final String DEFAULT_HOST = "192.168.1.100:18765";
    public static final String DEFAULT_TOKEN = "";

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREF, Context.MODE_PRIVATE);
    }

    public static String getHost(Context c) {
        return prefs(c).getString("host", DEFAULT_HOST).trim();
    }

    public static void setHost(Context c, String host) {
        String clean = host.trim().replaceFirst("^https?://", "").replaceAll("/+$", "");
        prefs(c).edit().putString("host", clean).apply();
    }

    public static String getToken(Context c) {
        return prefs(c).getString("token", DEFAULT_TOKEN).trim();
    }

    public static void setToken(Context c, String token) {
        prefs(c).edit().putString("token", token.trim()).apply();
    }

    public static String baseUrl(Context c) {
        return "http://" + getHost(c);
    }

    public static boolean isEnabled(Context c) {
        return prefs(c).getBoolean("enabled", true);
    }

    public static void setEnabled(Context c, boolean en) {
        prefs(c).edit().putBoolean("enabled", en).apply();
    }

    public static long getLastTs(Context c) {
        return prefs(c).getLong("last_ts", 0L);
    }

    public static void setLastTs(Context c, long ts) {
        prefs(c).edit().putLong("last_ts", ts).apply();
    }

    public static String getLastSha(Context c) {
        return prefs(c).getString("last_sha", "");
    }

    public static void setLastSha(Context c, String sha) {
        prefs(c).edit().putString("last_sha", sha).apply();
    }

    public static String getLastPreview(Context c) {
        return prefs(c).getString("last_preview", "等待同步…");
    }

    public static void setLastPreview(Context c, String preview) {
        prefs(c).edit().putString("last_preview", preview).apply();
    }

    public static String getConnStatus(Context c) {
        return prefs(c).getString("conn_status", "stopped");
    }

    public static void setConnStatus(Context c, String st) {
        prefs(c).edit().putString("conn_status", st).apply();
    }

    public static String sha256Hex(byte[] data) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] dig = md.digest(data);
            StringBuilder sb = new StringBuilder(dig.length * 2);
            for (byte b : dig) {
                sb.append(String.format("%02x", b & 0xff));
            }
            return sb.toString();
        } catch (Exception e) {
            return "";
        }
    }
}
