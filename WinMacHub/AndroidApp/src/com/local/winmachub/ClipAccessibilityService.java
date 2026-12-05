package com.local.winmachub;

import android.accessibilityservice.AccessibilityService;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;

public class ClipAccessibilityService extends AccessibilityService {
    private long lastTriggerMs = 0L;
    private final Handler handler = new Handler(Looper.getMainLooper());

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event == null || !HubConfig.isEnabled(this)) return;
        CharSequence pkg = event.getPackageName();
        if (pkg != null && getPackageName().equals(pkg.toString())) return;

        int type = event.getEventType();
        if (type != AccessibilityEvent.TYPE_VIEW_CLICKED
                && type != AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED
                && type != AccessibilityEvent.TYPE_ANNOUNCEMENT) {
            return;
        }

        StringBuilder sb = new StringBuilder();
        if (event.getText() != null) {
            for (CharSequence cs : event.getText()) {
                if (cs != null) sb.append(cs).append(' ');
            }
        }
        if (event.getContentDescription() != null) {
            sb.append(event.getContentDescription()).append(' ');
        }
        if (type == AccessibilityEvent.TYPE_VIEW_CLICKED) {
            try {
                AccessibilityNodeInfo src = event.getSource();
                if (src != null) {
                    if (src.getText() != null) sb.append(src.getText()).append(' ');
                    if (src.getContentDescription() != null) sb.append(src.getContentDescription()).append(' ');
                    src.recycle();
                }
            } catch (Exception ignored) {}
        }

        String joined = sb.toString().toLowerCase();
        if (!(joined.contains("复制") || joined.contains("拷贝") || joined.contains("copy") || joined.contains("copied"))) {
            return;
        }

        long now = System.currentTimeMillis();
        if (now - lastTriggerMs < 1200) return;
        lastTriggerMs = now;

        handler.postDelayed(() -> {
            Intent i = new Intent(this, ClipboardCaptureActivity.class);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
            startActivity(i);
        }, 180);
    }

    @Override
    public void onInterrupt() {}
}
