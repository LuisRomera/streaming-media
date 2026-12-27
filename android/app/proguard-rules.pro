-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**

# The widget makes it by its name when a button is pressed.
-keep class * implements androidx.glance.appwidget.action.ActionCallback { <init>(); }
