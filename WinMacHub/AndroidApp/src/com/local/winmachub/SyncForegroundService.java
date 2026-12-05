package com.local.winmachub;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.OpenableColumns;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class SyncForegroundService extends Service {
    public static final String ACTION_START = "com.local.winmachub.ACTION_START";
    public static final String ACTION_STOP = "com.local.winmachub.ACTION_STOP";
    public static final String ACTION_PUSH_CLIP = "com.local.winmachub.ACTION_PUSH_CLIP";
    public static final String ACTION_STATE_CHANGED = "com.local.winmachub.ACTION_STATE_CHANGED";

    private static final String CH_SYNC = "winmachub_sync";
    private static final String CH_UPLOAD = "winmachub_upload";
    private static final int NOTIF_ID = 1001;

    public static volatile boolean isRunning = false;

    private volatile boolean workerActive = false;
    private Thread workerThread;
    private Handler mainHandler;
    private ClipboardManager clipboard;
    private ClipboardManager.OnPrimaryClipChangedListener clipListener;
    private static final ExecutorService ioPool = Executors.newCachedThreadPool();

    @Override
    public void onCreate() {
        super.onCreate();
        mainHandler = new Handler(Looper.getMainLooper());
        createChannels();
        clipboard = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        clipListener = () -> {
            if (clipboard == null || !clipboard.hasPrimaryClip()) return;
            ClipData cd = clipboard.getPrimaryClip();
            if (cd == null || cd.getItemCount() == 0) return;
            CharSequence cs = cd.getItemAt(0).coerceToText(this);
            if (cs == null) return;
            String text = cs.toString();
            if (text.isEmpty()) return;
            String sha = HubConfig.sha256Hex(text.getBytes(StandardCharsets.UTF_8));
            if (sha.equals(HubConfig.getLastSha(this))) return;
            pushTextAsync(this, text, false);
        };
        if (clipboard != null) {
            clipboard.addPrimaryClipChangedListener(clipListener);
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : ACTION_START;
        if (ACTION_STOP.equals(action)) {
            HubConfig.setEnabled(this, false);
            HubConfig.setConnStatus(this, "stopped");
            stopWorker();
            isRunning = false;
            sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(getPackageName()));
            stopForeground(STOP_FOREGROUND_REMOVE);
            stopSelf();
            return START_NOT_STICKY;
        }
        if (ACTION_PUSH_CLIP.equals(action)) {
            Intent cap = new Intent(this, ClipboardCaptureActivity.class);
            cap.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
            startActivity(cap);
            return START_STICKY;
        }

        HubConfig.setEnabled(this, true);
        isRunning = true;
        startForeground(NOTIF_ID, buildNotification("正在连接 Mac…", HubConfig.getLastPreview(this)));
        startWorker();
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        stopWorker();
        isRunning = false;
        if (clipboard != null && clipListener != null) {
            clipboard.removePrimaryClipChangedListener(clipListener);
        }
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void createChannels() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm == null) return;
        NotificationChannel ch1 = new NotificationChannel(CH_SYNC, "WinMac 常驻协同状态", NotificationManager.IMPORTANCE_LOW);
        ch1.setShowBadge(false);
        nm.createNotificationChannel(ch1);

        NotificationChannel ch2 = new NotificationChannel(CH_UPLOAD, "文件传输进度", NotificationManager.IMPORTANCE_DEFAULT);
        nm.createNotificationChannel(ch2);
    }

    private Notification buildNotification(String title, String text) {
        Intent openIntent = new Intent(this, MainActivity.class);
        PendingIntent openPi = PendingIntent.getActivity(this, 0, openIntent, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

        Intent pushIntent = new Intent(this, ClipboardCaptureActivity.class);
        pushIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
        PendingIntent pushPi = PendingIntent.getActivity(this, 1, pushIntent, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

        return new Notification.Builder(this, CH_SYNC)
                .setSmallIcon(R.drawable.ic_sync_tile)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setContentIntent(openPi)
                .addAction(new Notification.Action.Builder(null, "同步手机剪贴板", pushPi).build())
                .build();
    }

    private void updateNotif(String title, String text) {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm != null) {
            nm.notify(NOTIF_ID, buildNotification(title, text));
        }
    }

    private synchronized void startWorker() {
        if (workerActive && workerThread != null && workerThread.isAlive()) return;
        workerActive = true;
        workerThread = new Thread(this::pollLoop, "WinMacPollThread");
        workerThread.start();
    }

    private synchronized void stopWorker() {
        workerActive = false;
        if (workerThread != null) {
            workerThread.interrupt();
            workerThread = null;
        }
    }

    private void pollLoop() {
        while (workerActive) {
            HttpURLConnection conn = null;
            try {
                long since = HubConfig.getLastTs(this);
                String token = HubConfig.getToken(this);
                String u = HubConfig.baseUrl(this) + "/api/poll?since=" + since + "&t=" + URLEncoder.encode(token, "UTF-8");
                conn = (HttpURLConnection) new URL(u).openConnection();
                conn.setConnectTimeout(5000);
                conn.setReadTimeout(30000);
                conn.setRequestMethod("GET");

                int code = conn.getResponseCode();
                if (code == 200) {
                    if (!"online".equals(HubConfig.getConnStatus(this))) {
                        HubConfig.setConnStatus(this, "online");
                        updateNotif("已连接 Mac · 双向剪贴板同步中", HubConfig.getLastPreview(this));
                        sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(getPackageName()));
                    }
                    String body = readAll(conn.getInputStream());
                    JSONObject obj = new JSONObject(body);
                    if (obj.optBoolean("changed", false)) {
                        JSONObject item = obj.optJSONObject("item");
                        if (item != null) {
                            handleRemoteItem(item);
                        }
                    }
                } else {
                    throw new RuntimeException("HTTP " + code);
                }
            } catch (Exception e) {
                if (!workerActive) break;
                HubConfig.setConnStatus(this, "reconnecting");
                updateNotif("连接中断，正在重连 Mac…", e.getMessage() != null ? e.getMessage() : "请确认在同一热点/Wi-Fi");
                sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(getPackageName()));
                try {
                    Thread.sleep(2000);
                } catch (InterruptedException ignored) {
                    break;
                }
            } finally {
                if (conn != null) conn.disconnect();
            }
        }
    }

    private void handleRemoteItem(JSONObject item) {
        long ts = item.optLong("ts", 0);
        String kind = item.optString("kind", "text");
        String sha = item.optString("sha256", "");
        String origin = item.optString("origin", "mac");
        String originLabel = "win".equals(origin) ? "Windows" : "Mac";

        if (ts > HubConfig.getLastTs(this)) {
            HubConfig.setLastTs(this, ts);
        }

        if ("text".equals(kind)) {
            String text = item.optString("text", "");
            if (!text.isEmpty() && !sha.equals(HubConfig.getLastSha(this))) {
                HubConfig.setLastSha(this, sha);
                String snippet = text.replace('\n', ' ');
                if (snippet.length() > 60) snippet = snippet.substring(0, 60) + "…";
                String preview = "[" + originLabel + "] " + snippet;
                HubConfig.setLastPreview(this, preview);
                mainHandler.post(() -> {
                    if (clipboard != null) {
                        clipboard.setPrimaryClip(ClipData.newPlainText("WinMacHub", text));
                    }
                });
                updateNotif("已连接 Mac · 双向同步中", "收到 " + preview);
                sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(getPackageName()));
            }
        } else if ("image".equals(kind)) {
            String preview = "[" + originLabel + "] 图片截图 (可在面板查看)";
            HubConfig.setLastPreview(this, preview);
            updateNotif("已连接 Mac · 双向同步中", "收到 " + preview);
            sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(getPackageName()));
        }
    }

    public static void pushTextAsync(Context rawCtx, String text, boolean showToast) {
        Context ctx = rawCtx.getApplicationContext();
        if (text == null || text.trim().isEmpty()) return;
        ioPool.execute(() -> {
            HttpURLConnection conn = null;
            try {
                byte[] utf8 = text.getBytes(StandardCharsets.UTF_8);
                String sha = HubConfig.sha256Hex(utf8);
                if (sha.equals(HubConfig.getLastSha(ctx)) && !showToast) return;

                String token = HubConfig.getToken(ctx);
                String u = HubConfig.baseUrl(ctx) + "/api/clip/text?t=" + URLEncoder.encode(token, "UTF-8");
                conn = (HttpURLConnection) new URL(u).openConnection();
                conn.setConnectTimeout(5000);
                conn.setReadTimeout(8000);
                conn.setRequestMethod("POST");
                conn.setDoOutput(true);
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");

                JSONObject payload = new JSONObject();
                payload.put("text", text);
                byte[] body = payload.toString().getBytes(StandardCharsets.UTF_8);
                try (OutputStream os = conn.getOutputStream()) {
                    os.write(body);
                }
                int code = conn.getResponseCode();
                if (code == 200) {
                    HubConfig.setLastSha(ctx, sha);
                    String snip = text.replace('\n', ' ');
                    if (snip.length() > 50) snip = snip.substring(0, 50) + "…";
                    HubConfig.setLastPreview(ctx, "[手机] " + snip);
                    ctx.sendBroadcast(new Intent(ACTION_STATE_CHANGED).setPackage(ctx.getPackageName()));
                    if (showToast) toastMain(ctx, "已同步剪贴板到 Mac & Win");
                } else if (showToast) {
                    toastMain(ctx, "同步失败: HTTP " + code);
                }
            } catch (Exception e) {
                if (showToast) toastMain(ctx, "同步失败: " + e.getMessage());
            } finally {
                if (conn != null) conn.disconnect();
            }
        });
    }

    public static void uploadUriAsync(Context rawCtx, Uri uri) {
        Context ctx = rawCtx.getApplicationContext();
        ioPool.execute(() -> {
            HttpURLConnection conn = null;
            String fileName = queryDisplayName(ctx, uri);
            if (fileName == null || fileName.isEmpty()) {
                fileName = "phone_file_" + System.currentTimeMillis();
            }
            try {
                String token = HubConfig.getToken(ctx);
                String u = HubConfig.baseUrl(ctx) + "/api/upload?name="
                        + URLEncoder.encode(fileName, "UTF-8")
                        + "&t=" + URLEncoder.encode(token, "UTF-8");
                conn = (HttpURLConnection) new URL(u).openConnection();
                conn.setConnectTimeout(8000);
                conn.setReadTimeout(60000);
                conn.setRequestMethod("POST");
                conn.setDoOutput(true);
                conn.setChunkedStreamingMode(65536);
                conn.setRequestProperty("Content-Type", "application/octet-stream");

                try (InputStream is = ctx.getContentResolver().openInputStream(uri);
                     OutputStream os = conn.getOutputStream()) {
                    if (is == null) throw new RuntimeException("无法读取文件");
                    byte[] buf = new byte[65536];
                    int n;
                    while ((n = is.read(buf)) > 0) {
                        os.write(buf, 0, n);
                    }
                    os.flush();
                }
                int code = conn.getResponseCode();
                if (code == 200) {
                    toastMain(ctx, "已发送到 WinMacSync: " + fileName);
                } else {
                    toastMain(ctx, "发送失败 HTTP " + code + ": " + fileName);
                }
            } catch (Exception e) {
                toastMain(ctx, "发送失败: " + e.getMessage());
            } finally {
                if (conn != null) conn.disconnect();
            }
        });
    }

    private static String queryDisplayName(Context ctx, Uri uri) {
        try (Cursor c = ctx.getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) {
                int idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (idx >= 0) return c.getString(idx);
            }
        } catch (Exception ignored) {}
        String path = uri.getLastPathSegment();
        if (path != null && path.contains("/")) path = path.substring(path.lastIndexOf('/') + 1);
        return path;
    }

    private static void toastMain(Context ctx, String msg) {
        new Handler(Looper.getMainLooper()).post(() ->
                Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()
        );
    }

    private static String readAll(InputStream is) throws Exception {
        StringBuilder sb = new StringBuilder();
        try (BufferedReader br = new BufferedReader(new InputStreamReader(is, StandardCharsets.UTF_8))) {
            String line;
            while ((line = br.readLine()) != null) {
                sb.append(line);
            }
        }
        return sb.toString();
    }
}
