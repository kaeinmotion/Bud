# Flutter / Dart JNI classes must not be renamed
-keep class io.flutter.** { *; }
-keep class io.flutter.embedding.** { *; }

# Keep FlutterLlama plugin classes (data classes passed to/from JNI)
-keep class net.nativemind.flutter_llama.** { *; }

# Keep native method names so JNI linking survives R8
-keepclasseswithmembernames class * {
    native <methods>;
}

# Suppress warnings for optional Play Core deferred components (not used in this app)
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
-dontwarn net.nativemind.flutter_llama.FlutterLlamaPlugin
