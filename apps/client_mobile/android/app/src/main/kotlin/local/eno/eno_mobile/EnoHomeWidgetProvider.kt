package local.eno.eno_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class EnoHomeWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (widgetId in appWidgetIds) {
            val talkIntent = Intent(context, EnoAssistActivity::class.java).apply {
                action = Intent.ACTION_ASSIST
                putExtra("eno_assist_action", "talk")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val photoIntent = Intent(context, EnoAssistActivity::class.java).apply {
                action = Intent.ACTION_ASSIST
                putExtra("eno_assist_action", "photo")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val talkPending = PendingIntent.getActivity(
                context,
                widgetId * 2,
                talkIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val photoPending = PendingIntent.getActivity(
                context,
                widgetId * 2 + 1,
                photoIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val views = RemoteViews(context.packageName, R.layout.eno_home_widget).apply {
                setOnClickPendingIntent(R.id.eno_widget_root, talkPending)
                setOnClickPendingIntent(R.id.eno_widget_talk, talkPending)
                setOnClickPendingIntent(R.id.eno_widget_photo, photoPending)
            }
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }
}
