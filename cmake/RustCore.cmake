find_program(MEOW_CARGO cargo REQUIRED)
# 内核在单独的仓库 mmwx-group/meowX-rust-core，以子模块放在 core/
set(MEOW_RUST_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../core")
if(NOT EXISTS "${MEOW_RUST_DIR}/Cargo.toml")
  message(FATAL_ERROR "找不到 Rust 内核（core/ 是子模块）：先执行 git submodule update --init")
endif()
# 订阅等请求的 User-Agent 里带应用版本：取 pubspec.yaml 的 version，编译内核时经环境变量传入
set(MEOW_PUBSPEC "${CMAKE_CURRENT_SOURCE_DIR}/../pubspec.yaml")
file(STRINGS "${MEOW_PUBSPEC}" MEOW_PUBSPEC_VERSION REGEX "^version:")
string(REGEX REPLACE "^version:[ \t]*" "" MEOW_APP_VERSION "${MEOW_PUBSPEC_VERSION}")
# Use the short, job-private runner temp directory for MSBuild tracking files.
if(WIN32 AND DEFINED ENV{QA_RUST_BUILD_DIR})
  set(MEOW_CARGO_OUT "$ENV{QA_RUST_BUILD_DIR}")
else()
  set(MEOW_CARGO_OUT "${CMAKE_BINARY_DIR}/meow-rust")
endif()
if(WIN32)
  set(MEOW_NATIVE "meow_rust_tunnel.dll")
  if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64")
    set(MEOW_TARGET aarch64-pc-windows-msvc)
  else()
    set(MEOW_TARGET x86_64-pc-windows-msvc)
  endif()
  set(MEOW_TARGET_ARGS --target ${MEOW_TARGET})
  set(MEOW_TARGET_SUBDIR "/${MEOW_TARGET}")
else()
  set(MEOW_NATIVE "libmeow_rust_tunnel.so")
endif()
file(GLOB_RECURSE MEOW_RUST_SOURCES CONFIGURE_DEPENDS
  "${MEOW_RUST_DIR}/src/*.rs"
  "${MEOW_RUST_DIR}/tailscale-control/src/*.rs"
  "${MEOW_RUST_DIR}/vendor/netstack-smoltcp/src/*.rs")
set(MEOW_NATIVE_PATH "${MEOW_CARGO_OUT}${MEOW_TARGET_SUBDIR}/release/${MEOW_NATIVE}")
set(MEOW_BROKER_PATH "${MEOW_CARGO_OUT}${MEOW_TARGET_SUBDIR}/release/meowx-tun${CMAKE_EXECUTABLE_SUFFIX}")
# Windows 另编 TUN 辅助服务（meowx-helper.exe，见 src/desktop_helper.rs）：装一次后开 TUN 不再每次请求管理员权限
if(WIN32)
  set(MEOW_HELPER_PATH "${MEOW_CARGO_OUT}${MEOW_TARGET_SUBDIR}/release/meowx-helper${CMAKE_EXECUTABLE_SUFFIX}")
  set(MEOW_HELPER_BIN --bin meowx-helper)
endif()
# CMAKE：内核依赖的 boring-sys 编 BoringSSL 时调 cmake（cmake crate 先看这个环境变量，没有才找 PATH 里的 cmake）。
# Windows 上这条命令在 MSBuild 的自定义生成步骤里跑，PATH 里没有 VS 自带的 CMake，boring-sys 要重编时会报找不到 cmake；
# 直接交给它正在跑这次构建的同一个 cmake
add_custom_command(OUTPUT "${MEOW_NATIVE_PATH}" "${MEOW_BROKER_PATH}" ${MEOW_HELPER_PATH}
  COMMAND "${CMAKE_COMMAND}" -E env "MEOWX_APP_VERSION=${MEOW_APP_VERSION}" "CMAKE=${CMAKE_COMMAND}"
          "${MEOW_CARGO}" build --locked --release --lib --bin meowx-tun ${MEOW_HELPER_BIN} ${MEOW_TARGET_ARGS} --target-dir "${MEOW_CARGO_OUT}"
  WORKING_DIRECTORY "${MEOW_RUST_DIR}"
  DEPENDS ${MEOW_RUST_SOURCES} "${MEOW_RUST_DIR}/Cargo.toml" "${MEOW_RUST_DIR}/Cargo.lock" "${MEOW_RUST_DIR}/tailscale-control/Cargo.toml"
          "${MEOW_RUST_DIR}/vendor/netstack-smoltcp/Cargo.toml" "${MEOW_PUBSPEC}"
  VERBATIM)
add_custom_target(meow_rust_core ALL DEPENDS "${MEOW_NATIVE_PATH}" "${MEOW_BROKER_PATH}" ${MEOW_HELPER_PATH})
add_dependencies(${BINARY_NAME} meow_rust_core)
install(FILES "${MEOW_NATIVE_PATH}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)

install(PROGRAMS "${MEOW_BROKER_PATH}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
if(WIN32)
  if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64")
    set(MEOW_DRIVER_ARCH arm64)
  else()
    set(MEOW_DRIVER_ARCH amd64)
  endif()
  install(PROGRAMS "${MEOW_HELPER_PATH}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
  install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/wintun/${MEOW_DRIVER_ARCH}/wintun.dll" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
  install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/wintun/LICENSE.txt" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/wintun" COMPONENT Runtime)
endif()
