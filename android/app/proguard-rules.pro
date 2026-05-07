# Flutter / Dart JNI classes must not be renamed
-keep class io.flutter.** { *; }
-keep class io.flutter.embedding.** { *; }

# Keep FlutterLlama plugin classes (data classes passed to/from JNI)
-keep class net.nativemind.flutter_llama.** { *; }

# Keep native method names so JNI linking survives R8
-keepclasseswithmembernames class * {
    native <methods>;
}
