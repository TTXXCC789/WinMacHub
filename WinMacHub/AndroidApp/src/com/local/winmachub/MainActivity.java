package com.local.winmachub;

import android.Manifest;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.PowerManager;
import android.provider.Settings;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.net.URLEncoder;

public class MainActivity extends Activity {
    private static final int REQ_FILES = 101;
    private static final int REQ_NOTIF = 102;

    private View statusDot;
    private TextView statusTitle;
    private TextView statusPreview;
    private Button toggleBtn;
    private EditText hostInput;
    private EditText tokenInput;
    private LinearLayout nativePanel;
    private WebView webPanel;
    private Button tabNativeBtn;
    private Button tabWebBtn;

    private final BroadcastReceiver stateReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            refreshUi();
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().setStatusBarColor(Color.parseColor("#F4F6FA"));
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);

        buildUi();
        requestNotifIfNeeded();

        if (HubConfig.isEnabled(this) && !SyncForegroundService.isRunning) {
            Intent svc = new Intent(this, SyncForegroundService.class);
            svc.setAction(SyncForegroundService.ACTION_START);
            startForegroundService(svc);
        }
        refreshUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        IntentFilter f = new IntentFilter(SyncForegroundService.ACTION_STATE_CHANGED);
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(stateReceiver, f, Context.RECEIVER_NOT_EXPORTED);
        } else {
            registerReceiver(stateReceiver, f);
        }
        refreshUi();
    }

    @Override
    protected void onPause() {
        try { unregisterReceiver(stateReceiver); } catch (Exception ignored) {}
        super.onPause();
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_FILES && resultCode == RESULT_OK && data != null) {
            if (data.getClipData() != null) {
                int count = data.getClipData().getItemCount();
                for (int i = 0; i < count; i++) {
                    Uri u = data.getClipData().getItemAt(i).getUri();
                    if (u != null) SyncForegroundService.uploadUriAsync(this, u);
                }
                Toast.makeText(this, "正在发送 " + count + " 个文件到 WinMacSync…", Toast.LENGTH_SHORT).show();
            } else if (data.getData() != null) {
                Toast.makeText(this, "正在发送到 WinMacSync…", Toast.LENGTH_SHORT).show();
                SyncForegroundService.uploadUriAsync(this, data.getData());
            }
        }
    }

    private void requestNotifIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, REQ_NOTIF);
            }
        }
    }

    private int dp(int v) {
        return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics());
    }

    private GradientDrawable roundedBox(int fillColor, int radiusDp, int strokeColor) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(fillColor);
        d.setCornerRadius(dp(radiusDp));
        if (strokeColor != 0) d.setStroke(dp(1), strokeColor);
        return d;
    }

    private void buildUi() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.parseColor("#F4F6FA"));

        // Top Bar
        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        top.setPadding(dp(18), dp(14), dp(18), dp(10));

        TextView brand = new TextView(this);
        brand.setText("WinMac 办公套件");
        brand.setTextSize(19);
        brand.setTypeface(Typeface.DEFAULT_BOLD);
        brand.setTextColor(Color.parseColor("#111827"));
        LinearLayout.LayoutParams brandLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        top.addView(brand, brandLp);

        tabNativeBtn = makePillBtn("常驻协同", true, v -> switchView(true));
        tabWebBtn = makePillBtn("历史与文件", false, v -> switchView(false));
        LinearLayout.LayoutParams p1 = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        p1.rightMargin = dp(8);
        top.addView(tabNativeBtn, p1);
        top.addView(tabWebBtn, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)));
        root.addView(top);

        // Native Panel
        ScrollView scroll = new ScrollView(this);
        nativePanel = new LinearLayout(this);
        nativePanel.setOrientation(LinearLayout.VERTICAL);
        nativePanel.setPadding(dp(16), dp(4), dp(16), dp(24));

        // Card 1: Connection Status
        LinearLayout statusCard = makeCard();
        LinearLayout statusRow = new LinearLayout(this);
        statusRow.setOrientation(LinearLayout.HORIZONTAL);
        statusRow.setGravity(Gravity.CENTER_VERTICAL);

        statusDot = new View(this);
        LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(10), dp(10));
        dotLp.rightMargin = dp(8);
        statusDot.setBackground(roundedBox(Color.parseColor("#F59F00"), 10, 0));
        statusRow.addView(statusDot, dotLp);

        statusTitle = new TextView(this);
        statusTitle.setText("正在初始化…");
        statusTitle.setTextSize(15);
        statusTitle.setTypeface(Typeface.DEFAULT_BOLD);
        statusTitle.setTextColor(Color.parseColor("#111827"));
        statusRow.addView(statusTitle);
        statusCard.addView(statusRow);

        statusPreview = new TextView(this);
        statusPreview.setText("等待同步…");
        statusPreview.setTextSize(13);
        statusPreview.setTextColor(Color.parseColor("#4B5565"));
        statusPreview.setMaxLines(2);
        statusPreview.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams prevLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        prevLp.topMargin = dp(8);
        prevLp.bottomMargin = dp(12);
        statusCard.addView(statusPreview, prevLp);

        toggleBtn = makePrimaryBtn("启动后台常驻连接", v -> {
            if (SyncForegroundService.isRunning) {
                Intent s = new Intent(this, SyncForegroundService.class);
                s.setAction(SyncForegroundService.ACTION_STOP);
                startService(s);
            } else {
                Intent s = new Intent(this, SyncForegroundService.class);
                s.setAction(SyncForegroundService.ACTION_START);
                startForegroundService(s);
            }
        });
        statusCard.addView(toggleBtn);
        nativePanel.addView(statusCard);

        // Card 2: Quick Actions
        LinearLayout actCard = makeCard();
        actCard.addView(makeSectionTitle("快捷协同操作"));
        Button sendClipBtn = makePrimaryBtn("发送当前手机剪贴板到 Mac & Win", v -> pushCurrentClipboard());
        LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(46));
        bLp.topMargin = dp(10);
        actCard.addView(sendClipBtn, bLp);

        Button sendFileBtn = makeSecondaryBtn("选择手机照片 / 文件发送到 WinMacSync", v -> {
            Intent pick = new Intent(Intent.ACTION_GET_CONTENT);
            pick.setType("*/*");
            pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
            startActivityForResult(Intent.createChooser(pick, "选择发送到电脑的文件"), REQ_FILES);
        });
        LinearLayout.LayoutParams b2Lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(46));
        b2Lp.topMargin = dp(8);
        actCard.addView(sendFileBtn, b2Lp);

        TextView shareTip = new TextView(this);
        shareTip.setText("提示：在相册、微信或文件管理中直接点「分享 → WinMac 办公套件」，无需打开本界面即可后台传到 Mac 和 Windows。");
        shareTip.setTextSize(12);
        shareTip.setTextColor(Color.parseColor("#687387"));
        LinearLayout.LayoutParams tipLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        tipLp.topMargin = dp(10);
        actCard.addView(shareTip, tipLp);
        nativePanel.addView(actCard);

        // Card 3: Background Keep-alive & Auto-clipboard permissions
        LinearLayout permCard = makeCard();
        permCard.addView(makeSectionTitle("后台常驻与无感权限设置"));

        Button batteryBtn = makeSecondaryBtn("1. 允许后台高耗电 / 关闭电池优化", v -> {
            PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
            if (pm != null && !pm.isIgnoringBatteryOptimizations(getPackageName())) {
                Intent i = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS);
                i.setData(Uri.parse("package:" + getPackageName()));
                startActivity(i);
            } else {
                Toast.makeText(this, "已在电池优化白名单中", Toast.LENGTH_SHORT).show();
            }
        });
        LinearLayout.LayoutParams pBtnLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        pBtnLp.topMargin = dp(10);
        permCard.addView(batteryBtn, pBtnLp);

        Button accBtn = makeSecondaryBtn("2. 开启无障碍：手机点复制自动同步到电脑", v -> {
            startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS));
            Toast.makeText(this, "请找到「WinMac 超级剪贴板自动同步」并开启", Toast.LENGTH_LONG).show();
        });
        LinearLayout.LayoutParams aBtnLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        aBtnLp.topMargin = dp(8);
        permCard.addView(accBtn, aBtnLp);

        Button notifBtn = makeSecondaryBtn("3. 允许通知（保持常驻连接与快捷按钮）", v -> {
            Intent i = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS);
            i.putExtra(Settings.EXTRA_APP_PACKAGE, getPackageName());
            startActivity(i);
        });
        LinearLayout.LayoutParams nBtnLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        nBtnLp.topMargin = dp(8);
        permCard.addView(notifBtn, nBtnLp);
        nativePanel.addView(permCard);

        // Card 4: Server Settings
        LinearLayout cfgCard = makeCard();
        cfgCard.addView(makeSectionTitle("Mac 服务端地址与令牌"));
        hostInput = makeInput("Mac IP:端口 (如 192.168.1.100:18765)", HubConfig.getHost(this));
        tokenInput = makeInput("访问令牌", HubConfig.getToken(this));
        LinearLayout.LayoutParams inLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        inLp.topMargin = dp(10);
        cfgCard.addView(hostInput, inLp);
        LinearLayout.LayoutParams in2Lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        in2Lp.topMargin = dp(8);
        cfgCard.addView(tokenInput, in2Lp);

        Button saveBtn = makeSecondaryBtn("保存配置并重连", v -> {
            HubConfig.setHost(this, hostInput.getText().toString());
            HubConfig.setToken(this, tokenInput.getText().toString());
            Intent s = new Intent(this, SyncForegroundService.class);
            s.setAction(SyncForegroundService.ACTION_START);
            startForegroundService(s);
            Toast.makeText(this, "已保存并重新连接", Toast.LENGTH_SHORT).show();
        });
        LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
        sLp.topMargin = dp(10);
        cfgCard.addView(saveBtn, sLp);
        nativePanel.addView(cfgCard);

        scroll.addView(nativePanel);
        root.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        // Embedded WebView Panel for browsing history & downloading computer files
        webPanel = new WebView(this);
        webPanel.setVisibility(View.GONE);
        WebSettings ws = webPanel.getSettings();
        ws.setJavaScriptEnabled(true);
        ws.setDomStorageEnabled(true);
        webPanel.setWebViewClient(new WebViewClient());
        root.addView(webPanel, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        setContentView(root);
    }

    private void switchView(boolean showNative) {
        ((View) nativePanel.getParent()).setVisibility(showNative ? View.VISIBLE : View.GONE);
        webPanel.setVisibility(showNative ? View.GONE : View.VISIBLE);
        stylePill(tabNativeBtn, showNative);
        stylePill(tabWebBtn, !showNative);
        if (!showNative) {
            try {
                String url = HubConfig.baseUrl(this) + "/m?t=" + URLEncoder.encode(HubConfig.getToken(this), "UTF-8");
                webPanel.loadUrl(url);
            } catch (Exception ignored) {}
        }
    }

    private void pushCurrentClipboard() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            Toast.makeText(this, "当前手机剪贴板为空", Toast.LENGTH_SHORT).show();
            return;
        }
        ClipData cd = cm.getPrimaryClip();
        if (cd != null && cd.getItemCount() > 0) {
            CharSequence cs = cd.getItemAt(0).coerceToText(this);
            if (cs != null && cs.length() > 0) {
                SyncForegroundService.pushTextAsync(this, cs.toString(), true);
                return;
            }
        }
        Toast.makeText(this, "未读取到文字内容", Toast.LENGTH_SHORT).show();
    }

    private void refreshUi() {
        String st = HubConfig.getConnStatus(this);
        boolean running = SyncForegroundService.isRunning;
        if (!running) {
            statusDot.setBackground(roundedBox(Color.parseColor("#E03131"), 10, 0));
            statusTitle.setText("后台常驻已停止");
            toggleBtn.setText("启动后台常驻连接");
        } else if ("online".equals(st)) {
            statusDot.setBackground(roundedBox(Color.parseColor("#0CA678"), 10, 0));
            statusTitle.setText("已连接 Mac · 剪贴板实时同步中");
            toggleBtn.setText("停止后台连接");
        } else {
            statusDot.setBackground(roundedBox(Color.parseColor("#F59F00"), 10, 0));
            statusTitle.setText("正在重连 Mac (" + HubConfig.getHost(this) + ")…");
            toggleBtn.setText("停止后台连接");
        }
        statusPreview.setText("最近同步：" + HubConfig.getLastPreview(this));
    }

    private LinearLayout makeCard() {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.setBackground(roundedBox(Color.WHITE, 18, Color.parseColor("#120F172A")));
        card.setElevation(dp(2));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(12);
        card.setLayoutParams(lp);
        return card;
    }

    private TextView makeSectionTitle(String t) {
        TextView tv = new TextView(this);
        tv.setText(t);
        tv.setTextSize(14);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setTextColor(Color.parseColor("#111827"));
        return tv;
    }

    private Button makePrimaryBtn(String text, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setTextSize(14);
        b.setTypeface(Typeface.DEFAULT_BOLD);
        b.setBackground(roundedBox(Color.parseColor("#415FFF"), 12, 0));
        b.setOnClickListener(l);
        return b;
    }

    private Button makeSecondaryBtn(String text, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.parseColor("#111827"));
        b.setTextSize(13.5f);
        b.setBackground(roundedBox(Color.parseColor("#EDF1F7"), 12, Color.parseColor("#1F0F172A")));
        b.setOnClickListener(l);
        return b;
    }

    private Button makePillBtn(String text, boolean active, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextSize(12.5f);
        b.setPadding(dp(12), 0, dp(12), 0);
        stylePill(b, active);
        b.setOnClickListener(l);
        return b;
    }

    private void stylePill(Button b, boolean active) {
        if (active) {
            b.setBackground(roundedBox(Color.parseColor("#415FFF"), 18, 0));
            b.setTextColor(Color.WHITE);
        } else {
            b.setBackground(roundedBox(Color.WHITE, 18, Color.parseColor("#1F0F172A")));
            b.setTextColor(Color.parseColor("#4B5565"));
        }
    }

    private EditText makeInput(String hint, String val) {
        EditText et = new EditText(this);
        et.setHint(hint);
        et.setText(val);
        et.setTextSize(13.5f);
        et.setTextColor(Color.parseColor("#111827"));
        et.setSingleLine(true);
        et.setPadding(dp(12), dp(8), dp(12), dp(8));
        et.setBackground(roundedBox(Color.parseColor("#F4F6FA"), 10, Color.parseColor("#1F0F172A")));
        return et;
    }
}
