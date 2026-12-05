package com.local.winmachub;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.widget.Toast;

import java.util.ArrayList;

public class ShareReceiveActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        overridePendingTransition(0, 0);
        handleShare(getIntent());
        finish();
        overridePendingTransition(0, 0);
    }

    private void handleShare(Intent intent) {
        if (intent == null) return;
        String action = intent.getAction();
        if (Intent.ACTION_SEND.equals(action)) {
            Uri uri = intent.getParcelableExtra(Intent.EXTRA_STREAM);
            if (uri != null) {
                Toast.makeText(this, "正在发送到 WinMacSync…", Toast.LENGTH_SHORT).show();
                SyncForegroundService.uploadUriAsync(this, uri);
                return;
            }
            String text = intent.getStringExtra(Intent.EXTRA_TEXT);
            if (text != null && !text.isEmpty()) {
                Toast.makeText(this, "正在同步文字到电脑…", Toast.LENGTH_SHORT).show();
                SyncForegroundService.pushTextAsync(this, text, true);
            }
        } else if (Intent.ACTION_SEND_MULTIPLE.equals(action)) {
            ArrayList<Uri> uris = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (uris != null && !uris.isEmpty()) {
                Toast.makeText(this, "正在发送 " + uris.size() + " 个文件到 WinMacSync…", Toast.LENGTH_SHORT).show();
                for (Uri u : uris) {
                    if (u != null) SyncForegroundService.uploadUriAsync(this, u);
                }
            }
        }
    }
}
