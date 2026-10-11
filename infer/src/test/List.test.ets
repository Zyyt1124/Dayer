/*
 * 这个文件里**故意一条用例都没有**。它存在是因为 hvigor 的本地单测任务
 * （`hvigorw test`，或 DevEco 里点 Run All Tests）是**按模块全工程铺开**跑的：
 * 它会给 modules 数组里**每一个**模块生成一个 `.test/testability/pages/Index.ets`，
 * 而那个生成物里硬写死了 `import testsuite from '../../../src/test/List.test'`。
 * 模块没有这个文件 → 生成物解析不到 → `UnitTestArkTS` 编译期直接 FAIL，
 * 整个工程一条本地单测都跑不起来（实测：不是某条用例红，是 BUILD FAILED）。
 *
 * 所以它不是"占位符"而是**让测试图保持完整**的必要件。真正的用例为什么不在 infer：
 * 本模块是 NAPI C/C++ 算子，本地单测跑不在设备运行时上、**加载不了 .so**，
 * 在 src/test 里调 `biasOf` 只会得到"库不存在"。
 * 原生算子的正确性证据在 entry 那侧 —— `entry/src/ohosTest/ets/test/NativeBias.test.ets`
 * 拿它跟 common/EstimateBias.ets 的 ArkTS 参考实现逐位对拍（那是设备端测试）。
 */
export default function testsuite() {
}
