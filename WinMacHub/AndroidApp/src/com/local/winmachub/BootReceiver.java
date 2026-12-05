package com.local.winmachub;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (Intent.ACTION_BOOT_COMPLETED.equals(intent != null ? intent.getAction() : null)) {
            if (HubConfig.isEnabled(context)) {
                Intent svc = new Intent(context, SyncForegroundService.class);
                svc.setAction(SyncForegroundService.ACTION_START);
                context.startForegroundService(svc);
            }
        }
    }
}
