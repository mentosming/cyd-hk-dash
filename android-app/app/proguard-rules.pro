# Keep Kotlinx Serialization generated serializers
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.kmai.hkcardash.**$$serializer { *; }
-keepclassmembers class com.kmai.hkcardash.** {
    *** Companion;
}
-keepclasseswithmembers class com.kmai.hkcardash.** {
    kotlinx.serialization.KSerializer serializer(...);
}
