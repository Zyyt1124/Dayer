# Dayer 端侧推理模块（infer.hsp）的原生构建脚本。
#
# ⚠️ 与 CLAUDE.md §6.5 的偏差，必须说清：文档写的是「编译配置：BUILD.gn」，
# 但 GN 是 OpenHarmony **源码**构建体系（编整机、编系统镜像用的）。应用工程（hvigor）
# 接原生代码走的是 CMake + build-profile.json5 里的 externalNativeOptions，
# 由 DevEco 自带的 ohos.toolchain.cmake 驱动交叉编译。
# 所以这里是 CMakeLists.txt，不是 BUILD.gn —— 造一个用不上的 BUILD.gn 只会是死文件。
#
# C++ 标准不由本文件设定，而是由 build-profile.json5 的 cppFlags("-std=c++17") 传进来，
# 与 DevEco 官方 Shared Library 模板一致：标准只在一处定义，避免两个 -std 互相打架。

cmake_minimum_required(VERSION 3.5.0)
project(dayer_infer)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

if(DEFINED PACKAGE_FIND_FILE)
    include(${PACKAGE_FIND_FILE})
endif()

include_directories(${NATIVERENDER_ROOT_PATH}
                    ${NATIVERENDER_ROOT_PATH}/include)

# 库名决定产物名：libinfer.so，与 napi_module.cpp 里 nm_modname = "infer"
# 以及 entry 侧的 import ... from 'libinfer.so' 三处必须一致。
add_library(infer SHARED napi_module.cpp)
target_link_libraries(infer PUBLIC libace_napi.z.so)
