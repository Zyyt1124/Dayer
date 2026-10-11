/*
 * Dayer 端侧推理模块（infer.hsp）的原生算子。
 *
 * 这一片搬的是「个性化系数算法」：把 entry/src/main/ets/common/EstimateBias.ets 的
 * 中位倍率 + 四分位（线性插值）在原生侧重算一遍。它是本工程里唯一「有点统计味道、
 * 又完全无副作用」的计算，搬过来最不容易出错，也最好对拍。
 *
 * ⚠️ 把这一片的真实价值说清楚：3~20 条样本的排序，在 C++ 里并不比 ArkTS 快。
 * 做它是为了**把 HSP + NAPI 这条通路建起来**，并兑现答辩材料里
 * 「端侧轻量推理（HSP 共享模块 + NAPI 桥接 C/C++）」这条承诺。
 * 真正的性能戏份是后续的「后台任务与分片恢复」。
 *
 * ⚠️ API 版本纪律（CLAUDE.md §5）：磁盘上只装了 API 26 的 SDK，编译头就是 API 26 的，
 * 所以只能使用 @since ≤ 15 的符号。本文件用到的 napi_* 函数已逐个核对
 * native_api.h 里的 @since 标注，**全部是 @since 10**：
 *   napi_get_cb_info / napi_get_array_length / napi_get_element / napi_get_value_double /
 *   napi_get_value_int32 / napi_create_array_with_length / napi_create_int32 /
 *   napi_create_double / napi_set_element / napi_define_properties / napi_throw_error /
 *   napi_module_register。
 *
 * ⚠️ 与 ArkTS 参考实现的关系：entry 侧的 EstimateBias.ets 是**语义所有者**，本文件是它的镜像。
 * 两边的一致性由 entry/src/ohosTest 的「逐位对拍」保证 —— 断言的**完全相等**而不是近似相等，
 * 所以下面插值表达式的结合顺序必须与 EstimateBias.percentile 一字不差，换个顺序就可能差一个 ulp。
 */

#include "napi/native_api.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace {

/*
 * 这几个常量镜像自 entry/src/main/ets/common/EstimateBias.ets 的同名常量。
 * 那边是唯一的语义所有者；这边只是为了在原生侧重算一遍。
 *
 * ⚠️ 漂移风险靠对拍语料兜住：语料里**故意有 10 倍与 0.01 倍的样本**，
 * 夹紧范围一旦漂开，对拍立刻红。
 */
constexpr int32_t kMinSamples = 3;   // EstimateBias.MIN_SAMPLES
constexpr int32_t kAnyCategory = -1; // EstimateBias.ANY_CATEGORY
constexpr double kMinRatio = 0.2;    // EstimateBias.MIN_RATIO
constexpr double kMaxRatio = 5.0;    // EstimateBias.MAX_RATIO

/*
 * 返回值的布局：原生边界**进裸数组、出裸数组**（对称，且绕开 napi 对象映射到
 * ArkTS 接口时的结构化类型风险）。五个槽位的顺序由 infer/Index.ets 还原成 BiasOutcome。
 */
constexpr size_t kOutFields = 5;
constexpr size_t kOutReady = 0;       // 0/1，int32
constexpr size_t kOutSampleCount = 1; // 参与统计的样本条数，int32
constexpr size_t kOutMedian = 2;      // 中位倍率，double
constexpr size_t kOutRatioLow = 3;    // 四分位下界，double
constexpr size_t kOutRatioHigh = 4;   // 四分位上界，double

double ClampRatio(double ratio) {
    if (ratio < kMinRatio) {
        return kMinRatio;
    }
    if (ratio > kMaxRatio) {
        return kMaxRatio;
    }
    return ratio;
}

/**
 * 线性插值分位数（等价 Excel 的 PERCENTILE.INC）。
 * 与 EstimateBias.percentile 逐字对应，**结合顺序不可改**（见文件头）。
 */
double Percentile(const std::vector<double> &sorted, double p) {
    if (sorted.size() == 1) {
        return sorted[0];
    }
    const double index = p * (static_cast<double>(sorted.size()) - 1.0);
    const double lower = std::floor(index);
    const double upper = std::ceil(index);
    if (lower == upper) {
        return sorted[static_cast<size_t>(lower)];
    }
    return sorted[static_cast<size_t>(lower)] * (upper - index) +
           sorted[static_cast<size_t>(upper)] * (index - lower);
}

/**
 * 取参数数组的长度；不是数组返回 -1。
 *
 * 刻意不单引一个 napi_is_array：直接问长度、看 status 就够了，少一个要核版本的符号。
 */
int32_t ArrayLength(napi_env env, napi_value value) {
    uint32_t length = 0;
    if (napi_get_array_length(env, value, &length) != napi_ok) {
        return -1;
    }
    return static_cast<int32_t>(length);
}

/**
 * 读数组第 index 个元素当数字。
 *
 * 读不到时返回 0，而不是抛错 —— 因为调用方（infer/Index.ets）是带类型的 ArkTS 包装，
 * 元素读不出来只可能是传了非数字；而 0 会在下面的「预估或实际 ≤ 0 就跳过」那条里被剔除，
 * 于是它**最多只是少算一条样本**，不会污染出错误的倍率。少掉的那条会体现在
 * sampleCount 上，而 sampleCount 正是对拍断言的一项，藏不住。
 */
double NumberAt(napi_env env, napi_value array, uint32_t index) {
    napi_value element = nullptr;
    if (napi_get_element(env, array, index, &element) != napi_ok) {
        return 0.0;
    }
    double value = 0.0;
    if (napi_get_value_double(env, element, &value) != napi_ok) {
        return 0.0;
    }
    return value;
}

/**
 * biasOf(estimates, actuals, categoryIds, targetCategory) → 五元数组
 *
 * 三个数组按同一下标组成一条样本。与 EstimateBias.estimateBias 逐句对应：
 * 先按分类过滤、再剔非法样本、再夹紧比值，样本不足 MIN_SAMPLES 时给 notReady
 * （此时倍率一律 1.0，与 BiasResult.notReady 一致）。
 *
 * 排序稳定性不影响结果：两边都只读**值**不读身份，std::sort 不稳定也不会改变
 * 排序后的值序列。
 */
napi_value BiasOf(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 4) {
        napi_throw_error(env, nullptr, "biasOf expects (estimates, actuals, categoryIds, targetCategory)");
        return nullptr;
    }

    const int32_t estimatesLen = ArrayLength(env, args[0]);
    const int32_t actualsLen = ArrayLength(env, args[1]);
    const int32_t categoriesLen = ArrayLength(env, args[2]);
    if (estimatesLen < 0 || actualsLen < 0 || categoriesLen < 0) {
        napi_throw_error(env, nullptr, "biasOf expects three arrays");
        return nullptr;
    }
    if (estimatesLen != actualsLen || estimatesLen != categoriesLen) {
        napi_throw_error(env, nullptr, "biasOf expects three arrays of equal length");
        return nullptr;
    }

    int32_t targetCategory = 0;
    if (napi_get_value_int32(env, args[3], &targetCategory) != napi_ok) {
        napi_throw_error(env, nullptr, "biasOf expects an integer targetCategory");
        return nullptr;
    }
    const double targetCategoryValue = static_cast<double>(targetCategory);

    std::vector<double> ratios;
    ratios.reserve(static_cast<size_t>(estimatesLen));
    for (int32_t i = 0; i < estimatesLen; ++i) {
        const uint32_t index = static_cast<uint32_t>(i);
        const double estimated = NumberAt(env, args[0], index);
        const double actual = NumberAt(env, args[1], index);
        const double category = NumberAt(env, args[2], index);

        // 分类过滤：targetCategory 为 ANY_CATEGORY(-1) 时不过滤
        if (targetCategory != kAnyCategory && category != targetCategoryValue) {
            continue;
        }
        // 预估或实际为 0 的样本算不出比值，直接跳过而不是当成 1.0 —— 那会稀释掉真实偏差
        if (estimated <= 0.0 || actual <= 0.0) {
            continue;
        }
        ratios.push_back(ClampRatio(actual / estimated));
    }

    const bool ready = static_cast<int32_t>(ratios.size()) >= kMinSamples;
    double median = 1.0;
    double low = 1.0;
    double high = 1.0;
    if (ready) {
        std::sort(ratios.begin(), ratios.end());
        median = Percentile(ratios, 0.5);
        low = Percentile(ratios, 0.25);
        high = Percentile(ratios, 0.75);
    }

    napi_value out = nullptr;
    if (napi_create_array_with_length(env, kOutFields, &out) != napi_ok) {
        napi_throw_error(env, nullptr, "biasOf failed to allocate the result array");
        return nullptr;
    }

    napi_value field = nullptr;
    napi_create_int32(env, ready ? 1 : 0, &field);
    napi_set_element(env, out, kOutReady, field);

    napi_create_int32(env, static_cast<int32_t>(ratios.size()), &field);
    napi_set_element(env, out, kOutSampleCount, field);

    napi_create_double(env, median, &field);
    napi_set_element(env, out, kOutMedian, field);

    napi_create_double(env, low, &field);
    napi_set_element(env, out, kOutRatioLow, field);

    napi_create_double(env, high, &field);
    napi_set_element(env, out, kOutRatioHigh, field);

    return out;
}

} // namespace

/*
 * 注册部分刻意留在**文件作用域**、不进上面的匿名命名空间 —— 官方 Shared Library 模板就是这么写的。
 * 匿名的会给 napi_module_register 这个构造函数式注册带来内部链接，而「内部链接的
 * __attribute__((constructor)) 还灵不灵」没有人实测过，没必要为了一点整洁去赌。
 */
EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"biasOf", nullptr, BiasOf, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module inferModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "infer",
    .nm_priv = ((void *)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterInferModule(void) {
    napi_module_register(&inferModule);
}
