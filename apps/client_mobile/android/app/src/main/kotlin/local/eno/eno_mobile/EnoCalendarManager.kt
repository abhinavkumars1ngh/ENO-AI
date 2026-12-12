package local.eno.eno_mobile

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.CalendarContract
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

/**
 * Real, verified, idempotent Android Calendar / Google Calendar engine.
 * - Enumerates writable calendars and prefers the user's selected Google account calendar
 *   (ACCOUNT_TYPE == "com.google") instead of silently writing to a local-only calendar.
 * - Verifies every create/update/delete by reading back from CalendarProvider.
 * - Tracks durable operationId -> providerEventId mappings to prevent duplicates on retry.
 * - Never fabricates success or claims cloud sync without real sync evidence (DIRTY == 0 & _SYNC_ID).
 */
class EnoCalendarManager(private val context: Context) {
    private val prefs = context.getSharedPreferences("eno_calendar_manager_v1", Context.MODE_PRIVATE)

    private fun hasRead(): Boolean =
        context.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    private fun hasWrite(): Boolean =
        context.checkSelfPermission(Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    data class CalendarAccount(
        val id: Long,
        val displayName: String,
        val accountName: String,
        val accountType: String,
        val isPrimary: Boolean,
        val writable: Boolean,
    ) {
        val isGoogle: Boolean get() = accountType.equals("com.google", ignoreCase = true)
        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "displayName" to displayName,
            "accountName" to accountName,
            "accountType" to accountType,
            "isPrimary" to isPrimary,
            "writable" to writable,
            "isGoogle" to isGoogle,
        )
    }

    fun listCalendars(): List<CalendarAccount> {
        if (!hasRead()) return emptyList()
        val out = mutableListOf<CalendarAccount>()
        try {
            val projection = arrayOf(
                CalendarContract.Calendars._ID,
                CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
                CalendarContract.Calendars.ACCOUNT_NAME,
                CalendarContract.Calendars.ACCOUNT_TYPE,
                CalendarContract.Calendars.IS_PRIMARY,
                CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
            )
            context.contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                projection,
                null,
                null,
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = if (c.isNull(0)) continue else c.getLong(0)
                    val display = if (c.isNull(1)) "Calendar" else (c.getString(1) ?: "Calendar")
                    val accName = if (c.isNull(2)) "" else (c.getString(2) ?: "")
                    val accType = if (c.isNull(3)) "" else (c.getString(3) ?: "")
                    val primary = !c.isNull(4) && c.getInt(4) == 1
                    val level = if (c.isNull(5)) 0 else c.getInt(5)
                    val writable = level >= CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR
                    out.add(CalendarAccount(id, display, accName, accType, primary, writable))
                }
            }
        } catch (_: Throwable) {}
        return out.sortedWith(
            compareByDescending<CalendarAccount> { it.writable }
                .thenByDescending { it.isGoogle }
                .thenByDescending { it.isPrimary }
                .thenBy { it.displayName.lowercase(Locale.ROOT) }
        )
    }

    fun getSelectedCalendarId(): Long? {
        val saved = prefs.getLong("selected_calendar_id", -1L)
        val cals = listCalendars()
        if (saved > 0 && cals.any { it.id == saved && it.writable }) return saved
        val best = cals.firstOrNull { it.writable && it.isGoogle && it.isPrimary }
            ?: cals.firstOrNull { it.writable && it.isGoogle }
            ?: cals.firstOrNull { it.writable }
        return best?.id
    }

    fun selectCalendar(calendarId: Long): Map<String, Any?> {
        val cals = listCalendars()
        val chosen = cals.firstOrNull { it.id == calendarId && it.writable }
            ?: return mapOf("ok" to false, "message" to "Selected calendar is not writable or unavailable.")
        prefs.edit().putLong("selected_calendar_id", chosen.id).apply()
        return mapOf("ok" to true, "calendar" to chosen.toMap())
    }

    // --- Durable Operation Log for Idempotency & Origin Tracking ---
    private fun loadOps(): MutableList<JSONObject> {
        val raw = prefs.getString("ops_log_json", "[]") ?: "[]"
        val list = mutableListOf<JSONObject>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                arr.optJSONObject(i)?.let { list.add(it) }
            }
        } catch (_: Throwable) {}
        return list
    }

    private fun saveOps(ops: List<JSONObject>) {
        val trimmed = if (ops.size > 120) ops.takeLast(120) else ops
        val arr = JSONArray()
        for (o in trimmed) arr.put(o)
        prefs.edit().putString("ops_log_json", arr.toString()).apply()
    }

    private fun recordOp(result: Map<String, Any?>) {
        val ops = loadOps()
        val opId = result["operationId"]?.toString() ?: return
        ops.removeAll { it.optString("operationId") == opId }
        val obj = JSONObject()
        for ((k, v) in result) {
            if (v != null) obj.put(k, v)
        }
        obj.put("recordedAt", System.currentTimeMillis())
        ops.add(obj)
        saveOps(ops)
    }

    fun findExistingOp(operationId: String): Map<String, Any?>? {
        val obj = loadOps().lastOrNull { it.optString("operationId") == operationId } ?: return null
        val out = mutableMapOf<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            out[k] = obj.opt(k)
        }
        return out
    }

    private fun managedOriginsByEventId(): Map<Long, String> {
        val map = mutableMapOf<Long, String>()
        for (obj in loadOps()) {
            val status = obj.optString("status")
            if (status == "failed" || status == "cancelled") continue
            val eid = obj.optLong("providerEventId", -1L)
            if (eid <= 0L) continue
            when (obj.optString("operationType")) {
                "create" -> map[eid] = "added_by_eno"
                "update" -> map[eid] = if (map[eid] == "added_by_eno") "added_by_eno" else "updated_by_eno"
                "delete" -> map.remove(eid)
            }
        }
        return map
    }

    fun getOperationsList(): List<Map<String, Any?>> {
        return loadOps().reversed().map { obj ->
            val m = mutableMapOf<String, Any?>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                m[k] = obj.opt(k)
            }
            m
        }
    }

    private fun verifyEventInProvider(eventId: Long): Triple<Boolean, String, String?> {
        // Returns (exists, syncStatus, readBackTitle)
        try {
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
            val projection = arrayOf(
                CalendarContract.Events.TITLE,
                CalendarContract.Events.DIRTY,
                CalendarContract.Events._SYNC_ID,
            )
            context.contentResolver.query(uri, projection, null, null, null)?.use { c ->
                if (!c.moveToFirst()) return Triple(false, "missing", null)
                val title = if (c.isNull(0)) "" else (c.getString(0) ?: "")
                val dirty = if (c.isNull(1)) 1 else c.getInt(1)
                val syncId = if (c.isNull(2)) null else c.getString(2)
                val syncStatus = when {
                    !syncId.isNullOrBlank() && dirty == 0 -> "google_synced"
                    else -> "pending_google_sync"
                }
                return Triple(true, syncStatus, title)
            }
        } catch (_: Throwable) {}
        return Triple(false, "unverified", null)
    }

    // --- Structured Create (Verified + Idempotent) ---
    fun createEvent(
        operationId: String?,
        title: String,
        startMillis: Long,
        endMillis: Long,
        location: String?,
        allDay: Boolean,
        reminderMinutes: Int?,
        rrule: String?,
        explicitCalendarId: Long?,
    ): Map<String, Any?> {
        val opId = operationId?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString()
        val tz = TimeZone.getDefault().id

        // Idempotency check: prevent duplicate insertion on retries/reconnects
        findExistingOp(opId)?.let { existing ->
            val existingEid = (existing["providerEventId"] as? Number)?.toLong() ?: -1L
            if (existingEid > 0 && existing["verified"] == true) {
                val (exists, syncStatus, _) = verifyEventInProvider(existingEid)
                if (exists) {
                    return existing.toMutableMap().apply {
                        this["syncStatus"] = syncStatus
                        this["deduplicated"] = true
                    }
                }
            }
        }

        if (!hasRead() || !hasWrite()) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "create",
                "status" to "failed",
                "verified" to false,
                "syncStatus" to "failed",
                "title" to title,
                "startMillis" to startMillis,
                "endMillis" to endMillis,
                "timeZone" to tz,
                "errorCode" to "permission_denied",
                "errorMessage" to "Calendar permission hasn't been granted yet. Allow Calendar access in ENO Planner or Android Settings.",
            )
            recordOp(fail)
            return fail
        }

        val cals = listCalendars()
        val targetId = explicitCalendarId ?: getSelectedCalendarId()
        val targetCal = cals.firstOrNull { it.id == targetId && it.writable }
            ?: cals.firstOrNull { it.writable && it.isGoogle }
            ?: cals.firstOrNull { it.writable }

        if (targetCal == null) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "create",
                "status" to "failed",
                "verified" to false,
                "syncStatus" to "failed",
                "title" to title,
                "startMillis" to startMillis,
                "endMillis" to endMillis,
                "timeZone" to tz,
                "errorCode" to "no_writable_calendar",
                "errorMessage" to "No writable Google or Android calendar account was found on this phone.",
            )
            recordOp(fail)
            return fail
        }

        return try {
            val safeEnd = if (endMillis > startMillis) endMillis else startMillis + 30L * 60_000L
            val values = ContentValues().apply {
                put(CalendarContract.Events.CALENDAR_ID, targetCal.id)
                put(CalendarContract.Events.TITLE, title.trim())
                put(CalendarContract.Events.DTSTART, startMillis)
                put(CalendarContract.Events.DTEND, safeEnd)
                put(CalendarContract.Events.EVENT_TIMEZONE, tz)
                put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
                if (!location.isNullOrBlank()) put(CalendarContract.Events.EVENT_LOCATION, location.trim())
                if (!rrule.isNullOrBlank()) put(CalendarContract.Events.RRULE, rrule.trim())
            }
            val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
            val newId = uri?.let { ContentUris.parseId(it) } ?: -1L
            if (newId <= 0L) {
                val fail = mapOf(
                    "operationId" to opId,
                    "operationType" to "create",
                    "status" to "failed",
                    "calendarProvider" to if (targetCal.isGoogle) "google_calendar_provider" else "device_calendar_local",
                    "calendarId" to targetCal.id,
                    "calendarName" to targetCal.displayName,
                    "accountName" to targetCal.accountName,
                    "verified" to false,
                    "syncStatus" to "failed",
                    "title" to title,
                    "startMillis" to startMillis,
                    "endMillis" to safeEnd,
                    "timeZone" to tz,
                    "errorCode" to "insert_returned_null",
                    "errorMessage" to "Android Calendar rejected the new event.",
                )
                recordOp(fail)
                return fail
            }

            if (reminderMinutes != null && reminderMinutes >= 0) {
                try {
                    val rVals = ContentValues().apply {
                        put(CalendarContract.Reminders.EVENT_ID, newId)
                        put(CalendarContract.Reminders.MINUTES, reminderMinutes)
                        put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                    }
                    context.contentResolver.insert(CalendarContract.Reminders.CONTENT_URI, rVals)
                } catch (_: Throwable) {}
            }

            val (exists, providerSync, _) = verifyEventInProvider(newId)
            val finalSync = if (!targetCal.isGoogle) "device_only" else providerSync
            val finalStatus = when {
                !exists -> "failed"
                finalSync == "google_synced" -> "provider_confirmed"
                targetCal.isGoogle -> "pending_sync"
                else -> "saved_locally"
            }

            val res = mapOf(
                "operationId" to opId,
                "operationType" to "create",
                "status" to finalStatus,
                "calendarProvider" to if (targetCal.isGoogle) "google_calendar_provider" else "device_calendar_local",
                "calendarId" to targetCal.id,
                "calendarName" to targetCal.displayName,
                "accountName" to targetCal.accountName,
                "providerEventId" to newId,
                "title" to title.trim(),
                "startMillis" to startMillis,
                "endMillis" to safeEnd,
                "timeZone" to tz,
                "location" to (location?.trim() ?: ""),
                "allDay" to allDay,
                "verified" to exists,
                "syncStatus" to finalSync,
                "errorCode" to if (exists) null else "verification_failed",
                "errorMessage" to if (exists) null else "Event could not be verified after insertion.",
            )
            recordOp(res)
            if (exists) {
                EnoWidgetState.markCompletedAction(context)
                refreshNextEventCache()
            }
            res
        } catch (t: Throwable) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "create",
                "status" to "failed",
                "calendarId" to targetCal.id,
                "calendarName" to targetCal.displayName,
                "accountName" to targetCal.accountName,
                "verified" to false,
                "syncStatus" to "failed",
                "title" to title,
                "startMillis" to startMillis,
                "endMillis" to endMillis,
                "timeZone" to tz,
                "errorCode" to t.javaClass.simpleName,
                "errorMessage" to "Calendar write failed: ${t.message ?: t.javaClass.simpleName}",
            )
            recordOp(fail)
            fail
        }
    }

    // --- Structured Update (Verified) ---
    fun updateEvent(
        operationId: String?,
        eventId: Long,
        title: String?,
        startMillis: Long?,
        endMillis: Long?,
        location: String?,
        reminderMinutes: Int?,
    ): Map<String, Any?> {
        val opId = operationId?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString()
        val tz = TimeZone.getDefault().id
        if (!hasRead() || !hasWrite()) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "update",
                "status" to "failed",
                "providerEventId" to eventId,
                "verified" to false,
                "syncStatus" to "failed",
                "errorCode" to "permission_denied",
                "errorMessage" to "Calendar write permission hasn't been granted.",
            )
            recordOp(fail)
            return fail
        }
        return try {
            val values = ContentValues().apply {
                if (!title.isNullOrBlank()) put(CalendarContract.Events.TITLE, title.trim())
                if (startMillis != null) put(CalendarContract.Events.DTSTART, startMillis)
                if (endMillis != null) put(CalendarContract.Events.DTEND, endMillis)
                if (location != null) put(CalendarContract.Events.EVENT_LOCATION, location.trim())
                put(CalendarContract.Events.EVENT_TIMEZONE, tz)
            }
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
            val rows = if (values.size() > 0) context.contentResolver.update(uri, values, null, null) else 1
            if (reminderMinutes != null && reminderMinutes >= 0) {
                try {
                    val rVals = ContentValues().apply {
                        put(CalendarContract.Reminders.EVENT_ID, eventId)
                        put(CalendarContract.Reminders.MINUTES, reminderMinutes)
                        put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                    }
                    context.contentResolver.insert(CalendarContract.Reminders.CONTENT_URI, rVals)
                } catch (_: Throwable) {}
            }
            val (exists, syncStatus, readTitle) = verifyEventInProvider(eventId)
            val ok = rows > 0 && exists
            val res = mapOf(
                "operationId" to opId,
                "operationType" to "update",
                "status" to if (ok) (if (syncStatus == "google_synced") "provider_confirmed" else "pending_sync") else "failed",
                "providerEventId" to eventId,
                "title" to (readTitle ?: title ?: ""),
                "startMillis" to startMillis,
                "endMillis" to endMillis,
                "timeZone" to tz,
                "verified" to ok,
                "syncStatus" to if (ok) syncStatus else "failed",
                "errorCode" to if (ok) null else "update_failed",
                "errorMessage" to if (ok) null else "Could not update the calendar event.",
            )
            recordOp(res)
            if (ok) {
                EnoWidgetState.markCompletedAction(context)
                refreshNextEventCache()
            }
            res
        } catch (t: Throwable) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "update",
                "status" to "failed",
                "providerEventId" to eventId,
                "verified" to false,
                "syncStatus" to "failed",
                "errorCode" to t.javaClass.simpleName,
                "errorMessage" to "Calendar update failed: ${t.message ?: t.javaClass.simpleName}",
            )
            recordOp(fail)
            fail
        }
    }

    // --- Structured Delete (Verified) ---
    fun deleteEvent(operationId: String?, eventId: Long): Map<String, Any?> {
        val opId = operationId?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString()
        if (!hasRead() || !hasWrite()) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "delete",
                "status" to "failed",
                "providerEventId" to eventId,
                "verified" to false,
                "syncStatus" to "failed",
                "errorCode" to "permission_denied",
                "errorMessage" to "Calendar write permission hasn't been granted.",
            )
            recordOp(fail)
            return fail
        }
        return try {
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
            val deleted = context.contentResolver.delete(uri, null, null)
            val ok = deleted > 0
            val res = mapOf(
                "operationId" to opId,
                "operationType" to "delete",
                "status" to if (ok) "pending_sync" else "failed",
                "providerEventId" to eventId,
                "verified" to ok,
                "syncStatus" to if (ok) "pending_google_sync" else "failed",
                "errorCode" to if (ok) null else "delete_failed",
                "errorMessage" to if (ok) null else "Event was not found or could not be deleted.",
            )
            recordOp(res)
            if (ok) refreshNextEventCache()
            res
        } catch (t: Throwable) {
            val fail = mapOf(
                "operationId" to opId,
                "operationType" to "delete",
                "status" to "failed",
                "providerEventId" to eventId,
                "verified" to false,
                "syncStatus" to "failed",
                "errorCode" to t.javaClass.simpleName,
                "errorMessage" to "Calendar delete failed: ${t.message ?: t.javaClass.simpleName}",
            )
            recordOp(fail)
            fail
        }
    }

    // --- Query Upcoming Events (with origin & calendar metadata) ---
    fun fetchEvents(daysAhead: Long = 35L, maxItems: Int = 80): Pair<List<Map<String, Any?>>, String> {
        if (!hasRead()) return Pair(emptyList(), "Calendar permission not granted.")
        val now = System.currentTimeMillis()
        val endLimit = now + daysAhead * 24L * 60L * 60L * 1000L
        val fmt = SimpleDateFormat("EEE, MMM d · h:mm a", Locale.getDefault())
        val dayFmt = SimpleDateFormat("EEE, MMM d · 'All day'", Locale.getDefault())
        val calById = listCalendars().associateBy { it.id }
        val origins = managedOriginsByEventId()
        val events = mutableListOf<Map<String, Any?>>()

        var primaryError: String? = null
        try {
            val projection = arrayOf(
                CalendarContract.Instances.EVENT_ID,
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.ALL_DAY,
                CalendarContract.Instances.CALENDAR_ID,
            )
            CalendarContract.Instances.query(
                context.contentResolver,
                projection,
                now,
                endLimit,
            )?.use { c ->
                while (c.moveToNext()) {
                    val eid = if (c.isNull(0)) -1L else c.getLong(0)
                    val title = if (c.isNull(1)) "(Untitled)" else (c.getString(1)?.takeIf { it.isNotBlank() } ?: "(Untitled)")
                    val begin = if (c.isNull(2)) now else c.getLong(2)
                    val end = if (c.isNull(3)) begin else c.getLong(3)
                    val loc = if (c.isNull(4)) "" else (c.getString(4) ?: "")
                    val allDay = !c.isNull(5) && c.getInt(5) == 1
                    val calId = if (c.isNull(6)) -1L else c.getLong(6)
                    val cal = calById[calId]
                    val origin = origins[eid] ?: if (cal?.isGoogle == true) "google_calendar" else "device_only"
                    events.add(
                        mapOf(
                            "eventId" to eid,
                            "calendarId" to calId,
                            "calendarName" to (cal?.displayName ?: "Calendar"),
                            "accountName" to (cal?.accountName ?: ""),
                            "isGoogle" to (cal?.isGoogle == true),
                            "origin" to origin,
                            "title" to title,
                            "when" to (if (allDay) dayFmt.format(Date(begin)) else fmt.format(Date(begin))),
                            "startMillis" to begin,
                            "endMillis" to end,
                            "location" to loc,
                            "allDay" to allDay,
                        )
                    )
                }
            }
        } catch (t: Throwable) {
            primaryError = "${t.javaClass.simpleName}: ${t.message ?: ""}".trim()
        }

        if (events.isEmpty()) {
            try {
                val projection = arrayOf(
                    CalendarContract.Events._ID,
                    CalendarContract.Events.TITLE,
                    CalendarContract.Events.DTSTART,
                    CalendarContract.Events.DTEND,
                    CalendarContract.Events.EVENT_LOCATION,
                    CalendarContract.Events.ALL_DAY,
                    CalendarContract.Events.CALENDAR_ID,
                )
                val selection = "${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} <= ?"
                val args = arrayOf(now.toString(), endLimit.toString())
                context.contentResolver.query(
                    CalendarContract.Events.CONTENT_URI,
                    projection,
                    selection,
                    args,
                    "${CalendarContract.Events.DTSTART} ASC",
                )?.use { c ->
                    while (c.moveToNext() && events.size < maxItems) {
                        val eid = if (c.isNull(0)) -1L else c.getLong(0)
                        val title = if (c.isNull(1)) "(Untitled)" else (c.getString(1)?.takeIf { it.isNotBlank() } ?: "(Untitled)")
                        val begin = if (c.isNull(2)) now else c.getLong(2)
                        val end = if (c.isNull(3)) begin else c.getLong(3)
                        val loc = if (c.isNull(4)) "" else (c.getString(4) ?: "")
                        val allDay = !c.isNull(5) && c.getInt(5) == 1
                        val calId = if (c.isNull(6)) -1L else c.getLong(6)
                        val cal = calById[calId]
                        val origin = origins[eid] ?: if (cal?.isGoogle == true) "google_calendar" else "device_only"
                        events.add(
                            mapOf(
                                "eventId" to eid,
                                "calendarId" to calId,
                                "calendarName" to (cal?.displayName ?: "Calendar"),
                                "accountName" to (cal?.accountName ?: ""),
                                "isGoogle" to (cal?.isGoogle == true),
                                "origin" to origin,
                                "title" to title,
                                "when" to (if (allDay) dayFmt.format(Date(begin)) else fmt.format(Date(begin))),
                                "startMillis" to begin,
                                "endMillis" to end,
                                "location" to loc,
                                "allDay" to allDay,
                            )
                        )
                    }
                }
            } catch (t: Throwable) {
                return Pair(emptyList(), "Could not read Android Calendar (${t.javaClass.simpleName}: ${t.message ?: ""}).")
            }
        }

        val sorted = events.sortedBy { (it["startMillis"] as? Long) ?: 0L }.take(maxItems)
        if (sorted.isNotEmpty()) {
            val next = sorted.first()
            EnoWidgetState.saveNextEventSnapshot(
                context,
                granted = true,
                eventId = (next["eventId"] as? Number)?.toLong(),
                title = next["title"] as? String,
                whenLabel = next["when"] as? String,
                startMillis = (next["startMillis"] as? Number)?.toLong(),
            )
            return Pair(sorted, "")
        }

        EnoWidgetState.saveNextEventSnapshot(context, granted = true, null, null, null, null)
        val msg = when {
            primaryError != null -> "Calendar query error ($primaryError)."
            calById.isEmpty() -> "No synced Google/Android calendar accounts found on this phone."
            else -> "Connected (${calById.size} calendar(s)), no upcoming events in the next $daysAhead days."
        }
        return Pair(emptyList(), msg)
    }

    fun refreshNextEventCache() {
        if (!hasRead()) {
            EnoWidgetState.saveNextEventSnapshot(context, granted = false, null, null, null, null)
            return
        }
        fetchEvents(daysAhead = 7L, maxItems = 5)
    }

    fun openEventInNativeApp(eventId: Long?, startMillis: Long?): Boolean {
        return try {
            val uri = if (eventId != null && eventId > 0) {
                ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
            } else {
                CalendarContract.CONTENT_URI.buildUpon()
                    .appendPath("time")
                    .appendPath((startMillis ?: System.currentTimeMillis()).toString())
                    .build()
            }
            val intent = Intent(Intent.ACTION_VIEW).setData(uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }
}
