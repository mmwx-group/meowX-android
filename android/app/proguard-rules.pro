
-keep class com.miaomiaowux.app.rust.models.**{ *; }

# app_links 的两参数调试日志包含订阅和扫码登录的完整 URI。
-assumenosideeffects class android.util.Log {
    public static int d(java.lang.String, java.lang.String);
}
