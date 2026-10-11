/**
 * Dayer 端侧推理模块（infer.hsp）的原生接口声明。
 *
 * 原生边界刻意保持**原始**：进裸数组、出裸数组。这样既对称，又绕开了
 * 「napi 造的对象映射到 ArkTS 接口」时的结构化类型风险（那条路没人实测过）。
 *
 * 返回数组的五个槽位：
 *   [0] ready        0/1，样本够不够下结论
 *   [1] sampleCount  真正参与统计的样本条数（已剔除非法值）
 *   [2] medianRatio  中位倍率（实际 ÷ 预估）
 *   [3] ratioLow     四分位下界
 *   [4] ratioHigh    四分位上界
 *
 * 调用方 infer/Index.ets 负责把它还原成带类型的 BiasOutcome。别直接用这个裸接口。
 */
export const biasOf: (estimates: number[], actuals: number[],
                      categoryIds: number[], targetCategory: number) => number[];
