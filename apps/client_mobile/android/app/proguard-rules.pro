# Keep Google AI Edge LiteRT-LM JNI classes, callbacks, and data models intact under R8.
-keep class com.google.ai.edge.litertlm.** { *; }
-keep interface com.google.ai.edge.litertlm.** { *; }
-keep class * implements com.google.ai.edge.litertlm.LiteRtLmJni$JniMessageCallback { *; }
-keep class com.google.ai.edge.litert.** { *; }
-keep interface com.google.ai.edge.litert.** { *; }
-keepclassmembers class * {
    void onMessage(java.lang.String);
    void onDone();
    void onError(int, java.lang.String);
}

# Keep Room / WorkManager generated Database_Impl & Initializers intact under AGP 9 R8 full-mode.
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.** { *; }
-keep class androidx.startup.** { *; }
-keep class androidx.health.connect.** { *; }
