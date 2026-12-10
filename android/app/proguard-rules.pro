# Play Core (Flutter deferred components: not used but referenced by Flutter embedding)
-dontwarn com.google.android.play.core.splitcompat.SplitCompatApplication
-dontwarn com.google.android.play.core.splitinstall.SplitInstallException
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManager
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManagerFactory
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest$Builder
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest
-dontwarn com.google.android.play.core.splitinstall.SplitInstallSessionState
-dontwarn com.google.android.play.core.splitinstall.SplitInstallStateUpdatedListener
-dontwarn com.google.android.play.core.tasks.OnFailureListener
-dontwarn com.google.android.play.core.tasks.OnSuccessListener
-dontwarn com.google.android.play.core.tasks.Task

# CameraX + mobile_scanner (QR / barcode scanner, mobile_scanner 7.x).
# CameraX 1.6.1, ML Kit, and mobile_scanner ship their own consumer ProGuard
# rules. Keep only Camera2Config and its Companion explicitly so R8 never
# strips the Kotlin companion field touched at plugin startup, instead of
# disabling R8 across all of androidx.camera.** (2,500+ classes).
-keep class androidx.camera.camera2.Camera2Config { *; }
-keep class androidx.camera.camera2.Camera2Config$Companion { *; }
-dontwarn androidx.camera.**
-dontwarn com.google.mlkit.**

# Credential Manager (passkeys, 3.3): it finds Google Play services' provider
# by reflection, which R8 would strip in a release build, leaving Android 9 to
# 13 with no provider (the rule Android's Credential Manager guide gives).
-if class androidx.credentials.CredentialManager
-keep class androidx.credentials.playservices.** {
  *;
}

# WorkManager (background task scheduling): work-runtime ships consumer rules
# for ListenableWorker constructors; keep SshTaskWorker's class name explicitly
# so persisted WorkManager jobs on existing installs always resolve it.
-keep class com.affluentlabs.zestssh.scheduler.SshTaskWorker { *; }

# Room (WorkManager keeps its jobs in a Room database, work-runtime 2.9.0 with room-runtime 2.5.0):
# Room makes WorkDatabase_Impl by its name and its no-argument constructor. room-runtime 2.5.0
# keeps the class only, and R8 in full mode then removes the constructor, so WorkManager fails as
# the app starts (InitializationProvider) and the app dies before its first frame. This is the
# rule later Room versions ship themselves.
-keep class * extends androidx.room.RoomDatabase { void <init>(); }

# WorkManager's input mergers (work-runtime 2.9.0): every job that runs once is given
# OverwritingInputMerger, which WorkManager makes by its name and its no-argument constructor.
# work-runtime keeps the class only, and R8 in full mode then removes the constructor
# (usage.txt: "androidx.work.OverwritingInputMerger: public void <init>()"), so the job fails
# before its worker is made: "NoSuchMethodException: androidx.work.OverwritingInputMerger.<init> []",
# "Could not create Input Merger" (seen on an emulator). A task scheduled to run once
# (TaskSchedulerManager, OneTimeWorkRequest) would never fire; a repeating one has no merger.
-keep class * extends androidx.work.InputMerger { void <init>(); }

# Keep annotations and generic signatures used by Kotlin, Gson, and Firebase.
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod

# A remote screen's texture (5.0): the Rust library's JNI function is found by this class's name
# and its method's (packages/zest_native/rust/src/screen/texture_android.rs).
-keep class com.affluentlabs.zestssh.screens.ScreenTextureNative { native <methods>; }
