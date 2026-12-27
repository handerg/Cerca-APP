# Keep Flutter, Shorebird, and Cerca native classes/services
-keep class io.flutter.** { *; }
-keep class com.example.cerca_app.** { *; }
-keep class androidx.biometric.** { *; }
-keep class androidx.core.content.FileProvider { *; }
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn com.google.android.play.core.**
