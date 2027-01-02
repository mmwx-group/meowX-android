const _useDevIdentity = bool.fromEnvironment('APP_DEV');

/// MeowX Rust 内核版的身份。它和 Go 内核版（meowC）是两个独立的应用，可以装在同一台设备上：
/// 安卓包名带 .rust；桌面端的可执行文件、数据目录、锁 / 控制端口文件、开机自启任务、
/// Windows 辅助服务名都用 [compactName]（MeowXRust），不碰 Go 内核版的同名东西。
/// 界面上显示的名字（[displayName]）和 Go 内核版一样是 MeowX；系统里的安装名（开始菜单、
/// 卸载列表、Linux 启动器）由打包脚本写成「MeowX Rust」以示区分。
class AppIdentity {
  static const isDev = _useDevIdentity;

  static const productName = 'MeowX';
  static const coreName = 'Trill';
  static const devSuffix = 'Dev';
  static const packageId = 'com.miaomiaowux.app.rust';

  static const compactName = isDev ? 'MeowXRust$devSuffix' : 'MeowXRust';
  static const displayName = isDev ? '$productName Dev' : productName;
  static const mainExecutableName = 'MeowXRust';
  static const coreExecutableName = '${compactName}Core';
  static const dataDirName = compactName;
  static const tunDeviceName = productName;
}

class WindowsHelperIdentity {
  static const serviceName = '${AppIdentity.compactName}HelperService';
  static const pipeName = '\\\\.\\pipe\\${AppIdentity.compactName}.Helper';
}
