# WorkManager (pulled in by ML Kit) opens its Room database by reflection:
# R8 removed WorkDatabase_Impl and the app crashed on launch with
# "Failed to create an instance of androidx.work.impl.WorkDatabase".
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-keep class androidx.startup.** { *; }
-dontwarn androidx.work.**

# ONNX Runtime (on-device formula reader) binds its Java classes from native code.
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# Fast ink (androidx.graphics low-latency rendering) calls into native code.
-keep class androidx.graphics.** { *; }
-keep class androidx.hardware.** { *; }
-dontwarn androidx.graphics.**
