import { BusinessError } from '@kit.BasicServicesKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { BiasResult, BiasSample, estimateBias, suggestedMinutes } from '../common/EstimateBias';
// 端侧推理模块（HSP + NAPI C/C++）。estimateBias 仍要留着 —— 原生不可用时靠它回退。
import { biasOf, BiasOutcome } from 'infer';
import { durationText, categoryText, priorityText, ratioText, QUICK_MINUTES } from '../model/TaskConstants';
import { endOfDay, formatDate, formatDateTime, startOfDay } from '../common/TimeUtil';
import {
  EstimateMode,
  EstimateTargetResult,
  EstimateTargetStatus,
  MAX_TARGET_MINUTES,
  estimateMinutesToTarget,
  floorToMinute,
  suggestedTargetTime
} from '../common/EstimateTarget';
import { RepeatRule, Task, TaskCategory, TaskPriority, TaskStatus } from '../model/Task';
import { Tag } from '../model/Tag';
import { CoachFeedback, CoachOutcome } from '../model/CoachFeedback';
import { HISTORY_LIMIT, TaskDao } from '../data/TaskDao';
import { CoachFeedbackDao } from '../data/CoachFeedbackDao';
import { TagDao } from '../data/TagDao';
import { SettingPair, SettingsDao } from '../data/SettingsDao';
import {
  MAX_TAG_LENGTH,
  primaryCategoryFromTagIds,
  TagNameError,
  toggleTagId,
  validateTagName
} from '../common/TagRules';
import { parseIntOrDefault, SettingKeys } from '../common/AppSettings';
import { ROUTE_TAGS, TaskRouteParam } from '../model/RouteName';
import { coldStartBias } from '../common/ReferenceClass';

const TAG: string = 'TaskEditPage';
/** 与 resources 里的 error_title_too_long 文案保持一致 */
const MAX_TITLE_LENGTH: number = 50;
const PRIORITIES: number[] = [TaskPriority.LOW, TaskPriority.MEDIUM, TaskPriority.HIGH];
const CATEGORIES: number[] = [
  TaskCategory.WORK,
  TaskCategory.STUDY,
  TaskCategory.LIFE,
  TaskCategory.ENTERTAINMENT,
  TaskCategory.FITNESS
];
const REPEATS: number[] = [RepeatRule.NONE, RepeatRule.DAILY, RepeatRule.WEEKLY, RepeatRule.MONTHLY];

/** 重复规则的 chip 文案。$r 的 key 必须是字面量，所以写成 if/else */
function repeatText(rule: number): Resource {
  if (rule === RepeatRule.DAILY) {
    return $r('app.string.repeat_daily');
  }
  if (rule === RepeatRule.WEEKLY) {
    return $r('app.string.repeat_weekly');
  }
  if (rule === RepeatRule.MONTHLY) {
    return $r('app.string.repeat_monthly');
  }
  return $r('app.string.repeat_none');
}

/**
 * 任务的录入 / 编辑页。
 *
 * 跳转参数只有 taskId（0 = 新建）与 createTime（0 = 用此刻，非 0 = 补记归属的那天零点），
 * 数据由本页自己向 DAO 查，不在路由栈上传递对象快照。
 * pathStack 由父页直接传入 —— 省掉 NavDestinationContext 的 onReady 回调，少一层 API。
 *
 * 间距一律用 .margin()：Row/Column 的 space 参数类型是 string | number，收不了 $r() 资源。
 */
@Component
export struct TaskEditPage {
  /** 0 表示新建 */
  taskId: number = 0;
  /**
   * 新任务归属的那一天（本地零点）；**0 = 用此刻**。注意它是「要写进去的值」，
   * 不是任务真实的创建时间（那是 loaded.createTime，只在编辑模式有值）。
   *
   * 由首页在「翻到历史日后补记」时传入。刻意是**未装饰的普通成员**（与 taskId 一致）：
   * 它只在压栈构造这一页时读一次，而这一页盖住首页期间首页不可能再改日期，
   * 所以「构造时快照」正是我们要的语义 —— 不要改成会跟着变的 @Prop。
   */
  createTime: number = 0;
  pathStack: NavPathStack = new NavPathStack();
  /** 保存成功后通知父页刷新列表 */
  onChanged: () => void = () => {};

  @State title: string = '';
  /** 输入框里的原始字符串，保存时才解析；直接存 number 会把「正在输入的中间态」抹掉 */
  @State estimatedText: string = '';
  @State priority: number = TaskPriority.MEDIUM;
  @State categoryId: number = TaskCategory.WORK;
  @State detail: string = '';
  @State deadline: number = 0;
  /** 缓冲时间（输入框原文），保存时解析为分钟 */
  @State bufferText: string = '';
  /** 预计开始时间戳，0 = 未设置；用于时间轴与「到点自动开始」 */
  @State planStartTime: number = 0;
  /** 重复规则 */
  @State repeatRule: number = RepeatRule.NONE;
  /** 重复截止（当天最后一刻），0 = 永久重复 */
  @State repeatEnd: number = 0;
  /** 已选标签 id（含内置标签 1–5 与自定义）；多选结果按 id 升序 */
  @State tagIds: number[] = [TaskCategory.WORK + 1];
  /** 全部可选的标签（异步载入） */
  @State allTags: Tag[] = [];
  /** 新建任务是否已成功保存过；保存后不再写草稿 */
  private saved: boolean = false;
  /** 草稿防抖定时器句柄，-1 表示没有排队的保存 */
  private draftTimer: number = -1;

  /**
   * 预计耗时的录入方式。DURATION = 0，与改动前完全一致；TARGET = 1 走「选目标时刻反算」。
   * @State：两个 chip 的选中态、以及 build() 里走哪一支，都读它。
   */
  @State estimateMode: number = EstimateMode.DURATION;
  /**
   * 目标完成时刻（毫秒，已对齐整分钟）。0 = 尚未选择。
   * @State：目标行上的文案读它。**刻意不落库** —— 本片不动 schema，重开任务即回到时长模式。
   */
  @State targetAt: number = 0;
  /**
   * 由目标时刻反算出的预计耗时。**目标模式下保存写的就是它**，与屏上显示的耗时同源。
   *
   * 为什么不在每次 build 里重算：重算要么引入 Date.now()（同一个目标算出的数字会随页面
   * 停留时间悄悄变小），要么拿 estimatedText 反推（那就失去了「定目标」的意义）。
   * 存下来 = 用户看到多少就存多少，与 coachSuggestedSnapshot 是同一条原则。
   */
  @State targetMinutes: number = 0;

  /**
   * 编辑模式下载入的原任务。
   * 保存时在它身上只覆盖用户可编辑的字段，这样 status / actualStartTime / actualEndTime
   * 等状态字段不会被这一页意外清掉。
   */
  private loaded: Task = new Task();

  /** 已完成任务的历史样本，用于算「你这类任务通常是预估的几倍」 */
  private history: BiasSample[] = [];
  /** 统计结果本体。页面只把要显示的几项拷进 @State（见 refreshBias） */
  private bias: BiasResult = BiasResult.notReady(0);
  /**
   * 建议所依据的预估分钟数。
   *
   * ⚠️ 刻意与输入框解耦：用户在输入框里手打的每一次都会更新它，但点「用这个数」
   * **不会**更新它。否则就会出现「建议 84 → 采纳 → 基于 84 再建议 118 → 采纳 → 165」
   * 的自我放大，每点一下数字往上滚一轮。
   */
  private baseMinutes: number = 0;

  /**
   * 上一次由「用这个数」**程序化**写进输入框的值。
   *
   * ⚠️ 存在的理由：给 `TextInput` 的 `text` 绑定赋一个新值，组件会**回调 onChange**，
   * 就像用户手打的一样。若那次 onChange 也去更新 baseMinutes，建议就会以自己为基准
   * 自我放大 —— 实测连点 4 下「用这个数」：60 → 90 → 135 → 203 → 305，
   * 每一下都乘一次中位倍率再取整，而每次屏幕上显示的「1.5 倍」都还是对的，
   * 只有输入框在偷偷滚雪球。编译器不报错、单测也测不出（这是纯 UI 交互回路）。
   *
   * 做法是记住「自己写进去的值」，在 onChange 里认出它并跳过基准更新 ——
   * 用一个值比较而不是一个布尔开关，是因为开关一旦没被消费就会卡住，
   * 把用户下一次真实的手打也吞掉。
   */
  private appliedSuggestion: string = '';

  @State biasReady: boolean = false;
  /** 当前参考倍率是否来自用户自己的历史（false = 通用起步参考） */
  @State biasPersonal: boolean = true;
  @State biasSampleCount: number = 0;
  /** 中位倍率的十分位整数（1.4 倍存 14），避免 @State 里放浮点 */
  @State biasRatioTenths: number = 10;
  @State biasSuggested: number = 0;
  /** 按四分位换算出「实际耗时多数落在」区间（分钟）；样本不足时为 0 */
  @State biasLowMinutes: number = 0;
  @State biasHighMinutes: number = 0;
  /** 事前预警：0 无 / 1 偏乐观（容易超时）/ 2 偏保守（留得太多） */
  @State biasWarnKind: number = 0;
  @State biasLowRatio: number = 1;
  @State biasHighRatio: number = 1;

  /**
   * 用户对当前这条建议的表态：0 未表态 / 1 采纳 / 2 驳回。
   *
   * **@State**：两个动作的高亮色要读它，属于渲染依赖。
   * 未表态**不落库**（见 recordCoachFeedback），所以那个 0 只活在内存里 ——
   * 库里这一列永远只可能是 1 或 2。
   */
  @State coachChoice: number = CoachOutcome.UNSPECIFIED;

  /**
   * 表态那一刻卡片上显示的建议值，以及那时的分类。
   *
   * ⚠️ 必须**当场快照**，不能等保存时再读 biasSuggested：建议会随用户改动预估 / 换分类
   * 而重算（refreshBias 的那三个调用点），保存时再读会记下一个用户从未见过的数。
   * 分类也要一起快照 —— 否则「换了分类之后才保存」会落一条 category_id 是新的、
   * suggested_minutes 却是旧分类算出来的自相矛盾记录。
   *
   * 两者都是**普通成员**，与 baseMinutes / appliedSuggestion 同类：只有 persist() 读它们，
   * 渲染路径一个字都不读，标成 @State 只会误导下一个人以为改它能刷新界面。
   */
  private coachSuggestedSnapshot: number = 0;
  private coachCategorySnapshot: number = -1;

  aboutToAppear(): void {
    // 历史与任务本体并行取，谁先回来都不影响另一个
    this.loadHistory();
    this.loadTags();
    if (this.taskId > 0) {
      this.load();
    } else {
      this.prepareNewTask();
    }
  }

  aboutToDisappear(): void {
    // 新建任务未保存就离开：自动存草稿（首页补记属于历史日，不参与草稿）
    this.flushDraftSave();
  }

  /** 字段变化后延迟 600ms 存草稿（频繁打字不逐字写库） */
  private scheduleDraftSave(): void {
    if (this.taskId !== 0 || this.createTime > 0 || this.saved) {
      return;
    }
    if (this.draftTimer !== -1) {
      clearTimeout(this.draftTimer);
    }
    this.draftTimer = setTimeout(() => {
      this.draftTimer = -1;
      if (!this.draftIsEmpty()) {
        this.saveDraft();
      }
    }, 600);
  }

  private flushDraftSave(): void {
    if (this.draftTimer !== -1) {
      clearTimeout(this.draftTimer);
      this.draftTimer = -1;
    }
    if (this.taskId === 0 && !this.saved && this.createTime === 0 && !this.draftIsEmpty()) {
      this.saveDraft();
    }
  }

  /** 载入全部标签（内置 1–5 + 自定义）；从标签管理页返回时 onWillShow 会再调一次 */
  private loadTags(): void {
    TagDao.listTags()
      .then((tags: Tag[]) => {
        this.allTags = tags;
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `load tags failed: ${err.code} ${err.message}`);
      });
  }

  /** 新建任务：有草稿先恢复草稿，否则套用「新建任务默认耗时」预设 */
  private prepareNewTask(): void {
    if (this.createTime > 0) {
      this.loadDefaultEstimate();
      return;
    }
    SettingsDao.get(SettingKeys.DRAFT_ACTIVE)
      .then((active: string) => {
        if (active === '1') {
          this.restoreDraft();
        } else {
          this.loadDefaultEstimate();
        }
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `read draft flag failed: ${err.code} ${err.message}`);
        this.loadDefaultEstimate();
      });
  }

  private loadDefaultEstimate(): void {
    SettingsDao.get(SettingKeys.DEFAULT_ESTIMATE)
      .then((raw: string) => {
        const minutes: number = parseIntOrDefault(raw, 0);
        if (minutes > 0 && this.estimatedText.length === 0) {
          this.estimatedText = minutes.toString();
          this.baseMinutes = minutes;
          this.refreshBias();
        }
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `read default estimate failed: ${err.code} ${err.message}`);
      });
  }

  private parseDraftTagIds(raw: string): number[] {
    const ids: number[] = [];
    if (raw.length === 0) {
      return ids;
    }
    const parts: string[] = raw.split(',');
    for (const part of parts) {
      const id: number = parseIntOrDefault(part, 0);
      if (id > 0) {
        ids.push(id);
      }
    }
    ids.sort((a: number, b: number) => a - b);
    return ids;
  }

  private restoreDraft(): void {
    const keys: string[] = [
      SettingKeys.DRAFT_TITLE, SettingKeys.DRAFT_DETAIL, SettingKeys.DRAFT_ESTIMATED,
      SettingKeys.DRAFT_PRIORITY, SettingKeys.DRAFT_CATEGORY, SettingKeys.DRAFT_DEADLINE,
      SettingKeys.DRAFT_BUFFER, SettingKeys.DRAFT_PLAN_START, SettingKeys.DRAFT_REPEAT_RULE,
      SettingKeys.DRAFT_REPEAT_END, SettingKeys.DRAFT_TAGS
    ];
    SettingsDao.getMany(keys)
      .then((values: string[]) => {
        this.title = values[0];
        this.detail = values[1];
        this.estimatedText = values[2];
        this.priority = parseIntOrDefault(values[3], TaskPriority.MEDIUM);
        this.categoryId = parseIntOrDefault(values[4], TaskCategory.WORK);
        this.deadline = parseIntOrDefault(values[5], 0);
        this.bufferText = values[6];
        this.planStartTime = parseIntOrDefault(values[7], 0);
        this.repeatRule = parseIntOrDefault(values[8], RepeatRule.NONE);
        this.repeatEnd = parseIntOrDefault(values[9], 0);
        this.tagIds = this.parseDraftTagIds(values[10]);
        if (this.tagIds.length === 0) {
          this.tagIds = [this.categoryId + 1];
        }
        this.baseMinutes = this.parseMinutes();
        this.refreshBias();
        showToast(this.getUIContext(), $r('app.string.toast_draft_restored'));
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `restore draft failed: ${err.code} ${err.message}`);
      });
  }

  private draftIsEmpty(): boolean {
    return this.title.trim().length === 0 && this.detail.trim().length === 0
      && this.estimatedText.length === 0 && this.bufferText.length === 0
      && this.deadline === 0 && this.planStartTime === 0
      && this.repeatRule === RepeatRule.NONE
      && (this.tagIds.length === 0 || (this.tagIds.length === 1 && this.tagIds[0] === 1));
  }

  private saveDraft(): void {
    const pairs: SettingPair[] = [
      new SettingPair(SettingKeys.DRAFT_ACTIVE, '1'),
      new SettingPair(SettingKeys.DRAFT_TITLE, this.title),
      new SettingPair(SettingKeys.DRAFT_DETAIL, this.detail),
      new SettingPair(SettingKeys.DRAFT_ESTIMATED, this.estimatedText),
      new SettingPair(SettingKeys.DRAFT_PRIORITY, this.priority.toString()),
      new SettingPair(SettingKeys.DRAFT_CATEGORY, this.categoryId.toString()),
      new SettingPair(SettingKeys.DRAFT_DEADLINE, this.deadline.toString()),
      new SettingPair(SettingKeys.DRAFT_BUFFER, this.bufferText),
      new SettingPair(SettingKeys.DRAFT_PLAN_START, this.planStartTime.toString()),
      new SettingPair(SettingKeys.DRAFT_REPEAT_RULE, this.repeatRule.toString()),
      new SettingPair(SettingKeys.DRAFT_REPEAT_END, this.repeatEnd.toString()),
      new SettingPair(SettingKeys.DRAFT_TAGS, this.tagIds.join(','))
    ];
    SettingsDao.setMany(pairs).catch((err: BusinessError) => {
      Logger.warn(TAG, `save draft failed: ${err.code} ${err.message}`);
    });
  }

  private clearDraft(): void {
    SettingsDao.set(SettingKeys.DRAFT_ACTIVE, '0').catch((err: BusinessError) => {
      Logger.warn(TAG, `clear draft failed: ${err.code} ${err.message}`);
    });
  }

  /** 切换一个标签的多选状态；若主分类（最小内置标签）变了，参考建议跟着重算 */
  private toggleTag(id: number): void {
    const prevCategory: number = this.categoryId;
    this.tagIds = toggleTagId(this.tagIds, id);
    this.categoryId = primaryCategoryFromTagIds(this.tagIds);
    if (this.categoryId !== prevCategory) {
      this.resetCoachChoice();
      this.refreshBias();
    }
    this.scheduleDraftSave();
  }

  /** 缓冲时间输入 → 分钟；非法或负数归 0，上限 24 小时 */
  private parseBuffer(): number {
    if (this.bufferText.length === 0) {
      return 0;
    }
    const parsed: number = Number.parseInt(this.bufferText, 10);
    if (Number.isNaN(parsed) || parsed < 0) {
      return 0;
    }
    return Math.min(parsed, 1440);
  }

  /**
   * 拉历史样本。
   * 失败只记日志**不弹提示**：拿不到历史的结果仅仅是少一条建议，
   * 不该因此拦住「录一个任务」这件正事。
   */
  private loadHistory(): void {
    TaskDao.queryCompletedDurations(HISTORY_LIMIT)
      .then((samples: BiasSample[]) => {
        this.history = samples;
        this.refreshBias();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `load history failed: ${err.code} ${err.message}`);
      });
  }

  /**
   * 重算建议。分类变了、预估改了、历史回来了，都要走这里。
   *
   * 走**端侧推理模块**（infer.hsp 的 NAPI C++ 算子）。原生取不到结果时回退到
   * common/EstimateBias 的 ArkTS 实现 —— 但**必须留日志**：静默回退等于让
   * 「原生没跑」这件事在屏幕上完全看不出来，正是本工程最忌讳的那类缺陷。
   *
   * ⚠️ 这里是全工程**唯一**调用原生算子的地方。别把这条调用挪进 common/ ——
   * 那边的模块被 entry/src/test 的本地单测 import，而本地单测加载不了 .so，
   * 挪过去会让那批单测成片红（理由同时写在 infer/Index.ets 的头注释里）。
   */
  private refreshBias(): void {
    let result: BiasResult = this.biasFromNativeOrFallback();
    // 自己的同类样本不足 3 条时，先用通用起步参考撑住核心体验，
    // 并在界面上标清楚「不是个人数据」；记录够了自动换回个人历史。
    let personal: boolean = result.ready;
    if (!result.ready) {
      result = coldStartBias(this.categoryId);
      personal = false;
    }
    this.bias = result;
    this.biasReady = result.ready;
    this.biasPersonal = personal;
    this.biasSampleCount = result.sampleCount;
    this.biasRatioTenths = Math.round(result.medianRatio * 10);
    this.biasSuggested = suggestedMinutes(this.baseMinutes, result);
    this.biasLowRatio = result.ratioLow;
    this.biasHighRatio = result.ratioHigh;
    const base: number = this.baseMinutes;
    if (result.ready && base > 0) {
      this.biasLowMinutes = Math.max(1, Math.round(base * result.ratioLow));
      this.biasHighMinutes = Math.max(1, Math.round(base * result.ratioHigh));
      // 与复盘建议的漂移阈值对齐：十倍位 >=12 说明通常超时，<=8 说明通常用不了这么久
      const tenths: number = Math.round(result.medianRatio * 10);
      if (tenths >= 12) {
        this.biasWarnKind = 1;
      } else if (tenths <= 8) {
        this.biasWarnKind = 2;
      } else {
        this.biasWarnKind = 0;
      }
    } else {
      this.biasLowMinutes = 0;
      this.biasHighMinutes = 0;
      this.biasWarnKind = 0;
    }
  }

  /** 把倍率映射到 0.5x ~ 2.0x 的区间条位置（百分比整数） */
  private ratioToPct(ratio: number): number {
    const minRatio: number = 0.5;
    const maxRatio: number = 2.0;
    const clamped: number = ratio < minRatio ? minRatio : (ratio > maxRatio ? maxRatio : ratio);
    return Math.round((clamped - minRatio) / (maxRatio - minRatio) * 100);
  }

  private bandLeftPct(): string {
    return Math.min(100, this.ratioToPct(this.biasLowRatio)).toString() + '%';
  }

  private bandWidthPct(): string {
    const width: number = Math.max(4, this.ratioToPct(this.biasHighRatio) - this.ratioToPct(this.biasLowRatio));
    return Math.min(100 - Math.min(100, this.ratioToPct(this.biasLowRatio)), width).toString() + '%';
  }

  private bandRightPct(): string {
    const left: number = Math.min(100, this.ratioToPct(this.biasLowRatio));
    const width: number = Math.max(4, this.ratioToPct(this.biasHighRatio) - this.ratioToPct(this.biasLowRatio));
    return Math.max(0, 100 - left - width).toString() + '%';
  }

  /**
   * 先问原生，问不到再回退。
   *
   * 历史样本是 BiasSample[]，而原生边界收的是裸数组（infer 是底层模块，
   * 不允许 import entry 的类型），所以这里拆成三个平行数组递过去。
   */
  private biasFromNativeOrFallback(): BiasResult {
    try {
      const estimates: number[] = [];
      const actuals: number[] = [];
      const categories: number[] = [];
      for (const sample of this.history) {
        estimates.push(sample.estimatedMinutes);
        actuals.push(sample.actualMinutes);
        categories.push(sample.categoryId);
      }
      const outcome: BiasOutcome = biasOf(estimates, actuals, categories, this.categoryId);
      return new BiasResult(outcome.ready, outcome.sampleCount,
        outcome.medianRatio, outcome.ratioLow, outcome.ratioHigh);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `native infer unavailable, falling back to ArkTS: ${e.code} ${e.message}`);
      return estimateBias(this.history, this.categoryId);
    }
  }

  /**
   * 撤回「已表态」，回到未表态。
   *
   * ⚠️ 这是**唯一**的失效入口，挂在三个用户动作点上：手输 onChange、QuickMinutes、
   * CategoryChips。为什么必须失效：biasSuggested 会随这三处 refreshBias() 重算，
   * 用户一旦动了其中任何一个，快照就与屏幕上当时显示过的建议不再对应 —— 此时照写
   * 会落一条 suggested_minutes **从未真正展示过**的脏数据，而且不报错、单测也测不出
   * （纯 UI 回路，与 appliedSuggestion 注释里那类缺陷同源）。
   *
   * ⚠️ **刻意不挂在 refreshBias() 里**：它会被 load() 与 loadHistory() 的迟到回调调用，
   * 那样一次晚到的历史回调就会把用户刚做出的表态悄悄抹掉。
   */
  private resetCoachChoice(): void {
    this.coachChoice = CoachOutcome.UNSPECIFIED;
    this.coachSuggestedSnapshot = 0;
    this.coachCategorySnapshot = -1;
  }

  /**
   * 落一条表态记录。**只有表过态才写** —— 用户没表态就没有行，
   * 表里因此不存在「被忽略了」这种噪音，分母才是干净的。
   *
   * 由 persist() 在任务存住**之后**调用：新建任务在 insert 之前根本没有 task_id 可用，
   * 所以两条路（新建 / 编辑）都延迟到保存时才落库，语义一致。
   */
  private recordCoachFeedback(taskId: number, minutes: number): void {
    if (this.coachChoice === CoachOutcome.UNSPECIFIED) {
      return;
    }
    // 零成本的防御：万一将来新增了一条改动预估或分类的路径却忘了调 resetCoachChoice，
    // 这里的快照就会与当前建议对不上 —— 那时宁可少记一条，也不要写脏数据。
    if (this.coachSuggestedSnapshot !== this.biasSuggested
      || this.coachCategorySnapshot !== this.categoryId) {
      Logger.warn(TAG, `coach choice dropped: snapshot no longer matches the card`);
      return;
    }
    const fb: CoachFeedback = new CoachFeedback();
    fb.taskId = taskId;
    fb.categoryId = this.categoryId;
    fb.suggestedMinutes = this.coachSuggestedSnapshot;
    fb.chosenMinutes = minutes;
    fb.outcome = this.coachChoice;
    fb.createTime = Date.now();
    // fire-and-forget，失败**只记日志、绝不弹 toast**：任务本身已经存住了，
    // 报「保存失败」是一句假话，用户会照着去重录一遍。
    // 与统计页复盘卡「查询失败宁可整块不显示也不对用户说假话」是同一条理由。
    CoachFeedbackDao.replace(fb).catch((err: BusinessError) => {
      Logger.error(TAG, `save coach feedback failed: ${err.code} ${err.message}`);
    });
  }

  private load(): void {
    TaskDao.queryById(this.taskId)
      .then((task: Task | null) => {
        if (task === null) {
          Logger.warn(TAG, `task ${this.taskId} not found`);
          return;
        }
        this.loaded = task;
        this.title = task.title;
        this.estimatedText = task.estimatedMinutes > 0 ? task.estimatedMinutes.toString() : '';
        this.priority = task.priority;
        this.categoryId = task.categoryId;
        this.detail = task.detail;
        this.deadline = task.deadline;
        this.bufferText = task.bufferMinutes > 0 ? task.bufferMinutes.toString() : '';
        this.planStartTime = task.planStartTime;
        this.repeatRule = task.repeatRule;
        this.repeatEnd = task.repeatEnd;
        this.tagIds = [task.categoryId + 1];
        TagDao.getTaskTagIds(this.taskId)
          .then((ids: number[]) => {
            if (ids.length > 0) {
              this.tagIds = ids;
            }
          })
          .catch((err: BusinessError) => {
            Logger.warn(TAG, `load task tags failed: ${err.code} ${err.message}`);
          });
        // 载入的是库里的估时，任何内存里的目标都不再与它对应
        // （正常路径下此时 targetAt 还是 0；这里防的是「查询回调晚于用户的一次选择」）
        this.clearTarget();
        // 刚载入一条既有任务，用户还没对当前这条建议表过态
        this.resetCoachChoice();
        // 载入的是用户原本填的数，它就是建议的基准
        this.baseMinutes = task.estimatedMinutes;
        this.refreshBias();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `load task ${this.taskId} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  /** 输入框里的文本 → 分钟数；非法输入一律归 0，由校验统一拦下 */
  private parseMinutes(): number {
    if (this.estimatedText.length === 0) {
      return 0;
    }
    const parsed: number = Number.parseInt(this.estimatedText, 10);
    return Number.isNaN(parsed) ? 0 : parsed;
  }

  private onSave(): void {
    const trimmed: string = this.title.trim();
    if (trimmed.length === 0) {
      showToast(this.getUIContext(), $r('app.string.error_title_required'));
      return;
    }
    if (trimmed.length > MAX_TITLE_LENGTH) {
      showToast(this.getUIContext(), $r('app.string.error_title_too_long'));
      return;
    }
    // 目标模式下输入框是隐藏的：必须存行上刚显示过的那个数（targetMinutes），
    // 而不是去解析用户看不见的 estimatedText。
    const minutes: number = this.estimateMode === EstimateMode.TARGET
      ? this.targetMinutes
      : this.parseMinutes();
    if (this.estimateMode === EstimateMode.TARGET && minutes <= 0) {
      // 不复用 error_estimated_invalid：屏幕上根本没有输入框，「要大于 0 分钟」对不上用户看到的东西
      showToast(this.getUIContext(), $r('app.string.error_target_required'));
      return;
    }
    if (minutes <= 0) {
      showToast(this.getUIContext(), $r('app.string.error_estimated_invalid'));
      return;
    }
    this.persist(trimmed, minutes);
  }

  private persist(title: string, minutes: number): void {
    const task: Task = this.loaded;
    task.title = title;
    task.estimatedMinutes = minutes;
    task.priority = this.priority;
    task.categoryId = this.categoryId;
    task.detail = this.detail;
    task.deadline = this.deadline;
    task.bufferMinutes = this.parseBuffer();
    task.planStartTime = this.planStartTime;
    task.repeatRule = this.repeatRule;
    task.repeatEnd = this.repeatRule === RepeatRule.NONE ? 0 : this.repeatEnd;

    if (this.taskId > 0) {
      task.id = this.taskId;
      TaskDao.update(task)
        .then(() => {
          TagDao.setTaskTagIds(this.taskId, this.tagIds)
            .catch((err: BusinessError) => {
              Logger.error(TAG, `save task tags failed: ${err.code} ${err.message}`);
            });
          // 任务已经存住了，此时才有资格把这次表态挂上去
          this.recordCoachFeedback(this.taskId, minutes);
          this.afterSave();
        })
        .catch((err: BusinessError) => {
          Logger.error(TAG, `update failed: ${err.code} ${err.message}`);
          showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
        });
      return;
    }

    // 补记（首页翻到历史日后新建）时用那天的本地零点，任务因此归属那一天；
    // 0 = 没有补记上下文（今天新建），沿用「就是此刻」。
    // ⚠️ 上面 taskId > 0 的分支已经 return —— 编辑既有任务永远走不到这里，
    // 所以这个字段不可能把老任务的创建时间改掉。
    // 刻意不在这里重新 startOfDay(this.createTime)：首页传进来的已经是零点，
    // 再规整一次只会把「调用方传了个半天中的时刻」这种 bug 悄悄抹掉，
    // 而这个值最终要落库、要对上验收 SQL 里的那个毫秒数。
    task.createTime = this.createTime > 0 ? this.createTime : Date.now();
    task.status = TaskStatus.NOT_STARTED;
    TaskDao.insert(task)
      .then((rowId: number) => {
        Logger.info(TAG, `created task id=${rowId}`);
        this.saved = true;
        this.clearDraft();
        TagDao.setTaskTagIds(rowId, this.tagIds)
          .catch((err: BusinessError) => {
            Logger.error(TAG, `save task tags failed: ${err.code} ${err.message}`);
          });
        // 表态要等拿到自增主键才有 task_id 可挂，所以落库只能在这一步之后
        this.recordCoachFeedback(rowId, minutes);
        this.afterSave();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `insert failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
      });
  }

  private afterSave(): void {
    // 先通知父页刷新，再出栈
    this.onChanged();
    this.pathStack.pop();
  }

  private pickDeadline(): void {
    const selected: Date = this.deadline > 0 ? new Date(this.deadline) : new Date();
    try {
      this.getUIContext().showDatePickerDialog({
        start: new Date(2000, 0, 1),
        end: new Date(2100, 11, 31),
        selected: selected,
        // onAccept 自 API 10 起废弃，用 onDateAccept
        onDateAccept: (value: Date) => {
          // 截止时间取当天最后一刻：「当天做完」不该被算成逾期
          this.deadline = endOfDay(value.getTime());
          this.scheduleDraftSave();
        }
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `showDatePickerDialog failed: ${e.code} ${e.message}`);
    }
  }

  /** 预计开始时间：日期 + 时刻（24 小时制），不用 showDatePicker 的默认视图 */
  private pickPlanStart(): void {
    const selected: Date = this.planStartTime > 0 ? new Date(this.planStartTime) : new Date();
    try {
      this.getUIContext().showDatePickerDialog({
        start: new Date(2000, 0, 1),
        end: new Date(2100, 11, 31),
        selected: selected,
        showTime: true,
        useMilitaryTime: true,
        onDateAccept: (value: Date) => {
          this.planStartTime = floorToMinute(value.getTime());
          this.scheduleDraftSave();
        }
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `showDatePickerDialog(planStart) failed: ${e.code} ${e.message}`);
    }
  }

  /** 重复截止日期（当天最后一刻）；选完立即确定，不再校验是否早于今天（允许今天截止） */
  private pickRepeatEnd(): void {
    const selected: Date = this.repeatEnd > 0 ? new Date(this.repeatEnd) : new Date();
    try {
      this.getUIContext().showDatePickerDialog({
        start: new Date(2000, 0, 1),
        end: new Date(2100, 11, 31),
        selected: selected,
        onDateAccept: (value: Date) => {
          this.repeatEnd = endOfDay(value.getTime());
          this.scheduleDraftSave();
        }
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `showDatePickerDialog(repeatEnd) failed: ${e.code} ${e.message}`);
    }
  }

  /**
   * 目标时刻失效。
   *
   * 不变量：targetAt / targetMinutes 非 0 ⇒ 它们与 estimatedText 描述同一个数。
   * 估时被别的入口改掉却不清理，就会出现「行上写着 18:00，存下去的却是别的分钟」——
   * 正是本工程最忌讳的静默不一致。
   */
  private clearTarget(): void {
    this.targetAt = 0;
    this.targetMinutes = 0;
  }

  /**
   * 估时变了才清目标。
   *
   * 用值比较而不是无条件清：切回精准时长时 TextInput 会带着 estimatedText 重建，
   * 若框架在重建时回放一次 onChange，无条件清会把刚选好的目标白白抹掉。
   * 与 appliedSuggestion 用「值」而不是布尔开关是同一个理由 —— 没有状态可卡死。
   */
  private invalidateTargetIfEstimateChanged(minutesText: string): void {
    if (minutesText === this.targetMinutes.toString()) {
      return;
    }
    this.clearTarget();
  }

  /** 只切视图。目标与估时原样保留：切来切去看一眼不该丢数据 */
  private switchEstimateMode(mode: number): void {
    if (this.estimateMode === mode) {
      return;
    }
    this.estimateMode = mode;
  }

  /**
   * 选目标完成时刻。
   *
   * 用**一个**对话框同时选日期与时刻（showTime + useMilitaryTime），而不是先日期再时刻
   * 弹两个：SDK 注明 showTime 为 true 时 onDateAccept 返回的 Date 的时分就来自选择器。
   * 两者都是 @since 10、未废弃，符合 API 15 锁定。
   */
  private pickTargetTime(): void {
    const now: number = Date.now();
    // 旧目标仍有效就从它改；0 或已过期则从「整分钟(now) + 当前预估」起步 ——
    // 不改直接确定时算回来正好还是原来的预估（见 suggestedTargetTime 注释）。
    const selected: Date = this.targetAt > now
      ? new Date(this.targetAt)
      : new Date(suggestedTargetTime(now, this.parseMinutes()));
    try {
      this.getUIContext().showDatePickerDialog({
        // 目标必须晚于现在，从今天零点起就够；仍允许选到今天早些时候，
        // 好让「目标时间要晚于现在」这条提示有真实可触发路径。
        start: new Date(startOfDay(now)),
        // 上限刻意放宽：太远的时刻要由 estimateMinutesToTarget 判成 TOO_FAR 并提示，
        // 而不是让对话框自己把用户拦住 —— 那样用户永远看不到那条文案。
        end: new Date(2100, 11, 31),
        selected: selected,
        showTime: true,
        // 必须开：否则选择器是 12 小时制 + AM/PM，行上却是 24 小时制的 HH:mm
        useMilitaryTime: true,
        onDateAccept: (value: Date) => {
          // 秒/毫秒可能继承自 selected，一律抹掉，上限边界才是确定的
          this.applyTargetTime(floorToMinute(value.getTime()));
        }
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `showDatePickerDialog(target) failed: ${e.code} ${e.message}`);
    }
  }

  /**
   * 计算并写入。**这是目标模式下唯一写 estimatedText 的地方。**
   *
   * 顺序与 QuickMinutes 一致：estimatedText → baseMinutes → resetCoachChoice → refreshBias。
   * - baseMinutes 必须跟着变：参考卡在目标模式隐藏，但切回精准时长后它就是基准；
   * - resetCoachChoice 必须调：估时变了，之前针对旧建议的表态不再成立；
   * - **绝不碰 appliedSuggestion**：此刻树里没有 TextInput，没有任何 onChange 会来消费它，
   *   留下的值会变成一个待消费的标记，下次真实输入恰好等于它时会被吞掉（见 80–93 行）。
   */
  private applyTargetTime(target: number): void {
    const result: EstimateTargetResult = estimateMinutesToTarget(target, Date.now());
    if (result.status !== EstimateTargetStatus.OK) {
      Logger.warn(TAG, `target rejected: status=${result.status} target=${target}`);
      // 两种失败都**什么都不写**：只写目标会让行上的时刻与将要保存的分钟数对不上。
      const message: Resource = result.status === EstimateTargetStatus.TOO_FAR
        ? $r('app.string.error_target_too_far', MAX_TARGET_MINUTES / 60)
        : $r('app.string.error_target_not_future');
      showToast(this.getUIContext(), message);
      return;
    }
    this.targetAt = target;
    this.targetMinutes = result.minutes;
    this.estimatedText = result.minutes.toString();
    this.baseMinutes = result.minutes;
    this.resetCoachChoice();
    this.refreshBias();
    this.scheduleDraftSave();
  }

  /**
   * 以下是若干 @Builder：直接读 this.* 因而随状态刷新。
   * 带值参数的 @Builder 不会因参数变化而重绘，选中态就会卡住不动 ——
   * 所以只有「文案永不变化」的 FieldLabel 才带参数。
   */
  @Builder
  FieldLabel(label: Resource) {
    Text(label)
      .fontSize($r('app.float.font_caption'))
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ bottom: $r('app.float.spacing_small') })
  }

  @Builder
  PriorityChips() {
    Row() {
      ForEach(PRIORITIES, (item: number) => {
        Text(priorityText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.priority === item ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.priority === item ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small') })
          .onClick(() => {
            this.priority = item;
          })
      }, (item: number) => `priority-${item}`)
    }
    .width('100%')
  }

  /**
   * 多标签选择（内置 1–5 + 自定义）。无参 @Builder，直接读 this.tagIds / allTags；
   * 选中态由 tagIds.indexOf 决定，切换后整体替换数组以触发刷新。
   */
  @Builder
  TagsChips() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.allTags, (tag: Tag) => {
          Text(tag.builtin ? categoryText(tag.id - 1) : tag.name)
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.tagIds.indexOf(tag.id) >= 0
              ? $r('app.color.card_background') : $r('app.color.text_primary'))
            .backgroundColor(this.tagIds.indexOf(tag.id) >= 0
              ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_small')
            })
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.toggleTag(tag.id);
            })
        }, (tag: Tag) => `alltag-${tag.id}-${tag.name}`)
      }
      .width('100%')

      Text($r('app.string.action_manage_tags'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .margin({ top: $r('app.float.spacing_xsmall') })
        .onClick(() => {
          this.pathStack.pushPathByName(ROUTE_TAGS, new TaskRouteParam(0));
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  PlanStartRow() {
    Row() {
      Text(this.planStartTime > 0 ? formatDateTime(this.planStartTime)
        : $r('app.string.plan_start_not_set'))
        .fontSize($r('app.float.font_body'))
        .fontColor(this.planStartTime > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Start)

      if (this.planStartTime > 0) {
        Text($r('app.string.action_clear'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.planStartTime = 0;
          })
      }
    }
    .width('100%')
    .height($r('app.float.height_input'))
    .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
    .backgroundColor($r('app.color.tag_background'))
    .borderRadius($r('app.float.radius_tag'))
    .onClick(() => {
      this.pickPlanStart();
    })
  }

  @Builder
  RepeatChips() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(REPEATS, (item: number) => {
        Text(repeatText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.repeatRule === item
            ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.repeatRule === item
            ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
          .onClick(() => {
            this.repeatRule = item;
            if (item === RepeatRule.NONE) {
              this.repeatEnd = 0;
            }
            this.scheduleDraftSave();
          })
      }, (item: number) => `repeat-${item}`)
    }
    .width('100%')
  }

  @Builder
  RepeatEndRow() {
    Row() {
      Text(this.repeatEnd > 0 ? formatDate(this.repeatEnd) : $r('app.string.repeat_end_not_set'))
        .fontSize($r('app.float.font_body'))
        .fontColor(this.repeatEnd > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Start)

      if (this.repeatEnd > 0) {
        Text($r('app.string.action_clear'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.repeatEnd = 0;
          })
      }
    }
    .width('100%')
    .height($r('app.float.height_input'))
    .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
    .backgroundColor($r('app.color.tag_background'))
    .borderRadius($r('app.float.radius_tag'))
    .margin({ top: $r('app.float.spacing_small') })
    .onClick(() => {
      this.pickRepeatEnd();
    })
  }

  /**
   * 预计耗时的录入方式切换。样式与 PriorityChips 完全一致（同一套 accent / tag_background /
   * radius_tag），用户不必学一种新控件。无参，选中态随 estimateMode 刷新。
   */
  @Builder
  EstimateModeChips() {
    Row() {
      Text($r('app.string.estimate_mode_duration'))
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.estimateMode === EstimateMode.DURATION
          ? $r('app.color.card_background') : $r('app.color.text_primary'))
        .backgroundColor(this.estimateMode === EstimateMode.DURATION
          ? $r('app.color.accent') : $r('app.color.tag_background'))
        .borderRadius($r('app.float.radius_tag'))
        .padding({
          left: $r('app.float.spacing_medium'),
          right: $r('app.float.spacing_medium'),
          top: $r('app.float.spacing_small'),
          bottom: $r('app.float.spacing_small')
        })
        .margin({ right: $r('app.float.spacing_small') })
        .onClick(() => {
          this.switchEstimateMode(EstimateMode.DURATION);
        })

      Text($r('app.string.estimate_mode_target'))
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.estimateMode === EstimateMode.TARGET
          ? $r('app.color.card_background') : $r('app.color.text_primary'))
        .backgroundColor(this.estimateMode === EstimateMode.TARGET
          ? $r('app.color.accent') : $r('app.color.tag_background'))
        .borderRadius($r('app.float.radius_tag'))
        .padding({
          left: $r('app.float.spacing_medium'),
          right: $r('app.float.spacing_medium'),
          top: $r('app.float.spacing_small'),
          bottom: $r('app.float.spacing_small')
        })
        .onClick(() => {
          this.switchEstimateMode(EstimateMode.TARGET);
        })
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_small') })
  }

  /**
   * 目标完成时刻行。样式照抄 DeadlineRow 的「整行可点」，但不带「清除」——
   * 目标模式下屏幕上只保留三样：模式切换、这一行、算出的耗时。
   */
  @Builder
  TargetTimeRow() {
    Row() {
      Text(this.targetAt > 0 ? formatDateTime(this.targetAt) : $r('app.string.target_not_set'))
        .fontSize($r('app.float.font_body'))
        .fontColor(this.targetAt > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Start)
    }
    .width('100%')
    .height($r('app.float.height_input'))
    .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
    .backgroundColor($r('app.color.tag_background'))
    .borderRadius($r('app.float.radius_tag'))
    .onClick(() => {
      this.pickTargetTime();
    })
  }

  /**
   * 快捷耗时选项。
   * ⚠️ 用 Flex + Wrap 而不是 Row：六个选项（最长的是「1小时30分钟」）在手机宽度下
   * 一行放不下，Row 会把最后一个挤出屏幕且无法触及 —— 实测截图上「2小时」整个看不到。
   * 换行后每个按钮都要有下边距，否则折行后两行会贴在一起。
   */
  @Builder
  QuickMinutes() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(QUICK_MINUTES, (item: number) => {
        Text(durationText(item))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_small'),
            right: $r('app.float.spacing_small'),
            top: $r('app.float.spacing_xsmall'),
            bottom: $r('app.float.spacing_xsmall')
          })
          .margin({
            right: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_xsmall')
          })
          .onClick(() => {
            this.estimatedText = item.toString();
            // 手选了别的时长，原先按目标时刻算出的数已不代表那个目标
            this.invalidateTargetIfEstimateChanged(item.toString());
            this.baseMinutes = item;
            // 估时换了，之前那次表态针对的建议已经不在了
            this.resetCoachChoice();
            this.refreshBias();
            this.scheduleDraftSave();
          })
      }, (item: number) => `quick-${item}`)
    }
    .width('100%')
    .margin({ top: $r('app.float.spacing_small') })
  }

  /**
   * 同类任务参考。
   *
   * 这是本期的核心 —— 把「你估时偏多少」放在**填预估的地方**。
   * 竞品调研里 UCL CHIWORK 2025 的实测结论是：只在事后并排展示「计划 vs 实际」
   * 对提升估时准确度没有显著效果。能改变行为的时点是「正在填这个数」的当下。
   *
   * 样本不足时直说不够，不给数字 —— 用两条记录编出来的倍率是编造，不是建议。
   */
  @Builder
  BiasCard() {
    Column() {
      Row() {
        Text($r('app.string.coach_reference_title'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Text(this.biasPersonal ? $r('app.string.coach_personal_badge') : $r('app.string.coach_prior_badge'))
          .fontSize($r('app.float.font_small'))
          .fontColor(this.biasPersonal ? $r('app.color.accent') : $r('app.color.text_tertiary'))
      }
      .width('100%')
      .margin({ bottom: $r('app.float.spacing_small') })

      if (this.biasReady) {
        // 预测区间条：把「一半情况下实际花多久」画在 0.5x~2.0x 的刻度上
        Row() {
          Blank()
            .width(this.bandLeftPct())
            .height(8)
          Row()
            .width(this.bandWidthPct())
            .height(8)
            .backgroundColor($r('app.color.accent'))
            .borderRadius(4)
          Blank()
            .width(this.bandRightPct())
            .height(8)
        }
        .width('100%')
        .height(8)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(4)
        .margin({ bottom: $r('app.float.spacing_small') })

        Row() {
          Text($r('app.string.coach_ready'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_secondary'))
          Text(ratioText(this.biasRatioTenths))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.accent'))
            .margin({ left: $r('app.float.spacing_xsmall') })
        }
        .width('100%')

        Row() {
          Row() {
            Text($r('app.string.coach_suggest_label'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
            Text(durationText(this.biasSuggested))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_primary'))
              .margin({ left: $r('app.float.spacing_xsmall') })
          }
          .layoutWeight(1)

          Text($r('app.string.coach_apply'))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.coachChoice === CoachOutcome.ADOPTED
              ? $r('app.color.accent') : $r('app.color.text_secondary'))
            .onClick(() => {
              // ⚠️ 表态必须记在下面那个提前 return **之前**：输入框里本来就是建议值时
              // 不会再触发 onChange，早退会连表态一起跳过 —— 用户「点一下确认采纳」就白点了。
              this.coachChoice = CoachOutcome.ADOPTED;
              this.coachSuggestedSnapshot = this.biasSuggested;
              this.coachCategorySnapshot = this.categoryId;
              // 只改输入框，不动 baseMinutes —— 连点两下得到的还是同一个数
              const applied: string = this.biasSuggested.toString();
              if (applied === this.estimatedText) {
                // 值没变就不会有 onChange 回调，别留下一个待消费的标记
                return;
              }
              this.appliedSuggestion = applied;
              this.estimatedText = applied;
            })

          Text($r('app.string.coach_reject'))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.coachChoice === CoachOutcome.REJECTED
              ? $r('app.color.accent') : $r('app.color.text_secondary'))
            .margin({ left: $r('app.float.spacing_large') })
            .onClick(() => {
              this.coachChoice = CoachOutcome.REJECTED;
              this.coachSuggestedSnapshot = this.biasSuggested;
              this.coachCategorySnapshot = this.categoryId;
              // 刻意**不动输入框** —— 驳回的含义就是「保留我自己的数」
            })
        }
        .width('100%')
        .margin({ top: $r('app.float.spacing_xsmall') })

        // 预测区间：不是给一个孤零零的数字，而是告诉你历史分布落在哪
        if (this.biasLowMinutes > 0 && this.biasHighMinutes > 0) {
          Flex({ wrap: FlexWrap.Wrap }) {
            Text($r('app.string.coach_range_label'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
            Text(durationText(this.biasLowMinutes))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
              .margin({ left: $r('app.float.spacing_xsmall'), right: $r('app.float.spacing_xsmall') })
            Text($r('app.string.coach_range_sep'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
              .margin({ right: $r('app.float.spacing_xsmall') })
            Text(durationText(this.biasHighMinutes))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
              .margin({ right: $r('app.float.spacing_xsmall') })
            Text($r('app.string.coach_range_tail'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .margin({ top: $r('app.float.spacing_small') })
        }

        // 事前预警：填的数如果和历史节奏明显不符，当场提醒
        if (this.biasWarnKind === 1) {
          Text(this.biasPersonal ? $r('app.string.coach_warn_under') : $r('app.string.coach_prior_warn_under'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.deviation_over'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_small') })
        } else if (this.biasWarnKind === 2) {
          Text(this.biasPersonal ? $r('app.string.coach_warn_over') : $r('app.string.coach_prior_warn_over'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.accent'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_small') })
        }

        // 表了态就要看得见。静默记录是本工程最忌讳的那类做法（同「原生没跑必须留日志」）。
        if (this.coachChoice !== CoachOutcome.UNSPECIFIED) {
          Text(this.coachChoice === CoachOutcome.ADOPTED
            ? $r('app.string.coach_adopted_note')
            : $r('app.string.coach_rejected_note'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.accent'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_small') })
        }

        if (this.biasPersonal) {
          Text($r('app.string.coach_basis', this.biasSampleCount))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_small') })
        } else {
          Text($r('app.string.coach_prior_note'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_small') })
        }
      } else {
        Text($r('app.string.coach_not_ready', this.biasSampleCount))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
    }
    .width('100%')
    .padding($r('app.float.spacing_medium'))
    .backgroundColor($r('app.color.tag_background'))
    .borderRadius($r('app.float.radius_tag'))
    .alignItems(HorizontalAlign.Start)
    .margin({ top: $r('app.float.spacing_small') })
  }

  @Builder
  DeadlineRow() {
    Row() {
      Text(this.deadline > 0 ? formatDate(this.deadline) : $r('app.string.deadline_not_set'))
        .fontSize($r('app.float.font_body'))
        .fontColor(this.deadline > 0 ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Start)

      if (this.deadline > 0) {
        Text($r('app.string.action_clear'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.deadline = 0;
          })
      }
    }
    .width('100%')
    .height($r('app.float.height_input'))
    .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
    .backgroundColor($r('app.color.tag_background'))
    .borderRadius($r('app.float.radius_tag'))
    .onClick(() => {
      this.pickDeadline();
    })
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {

          Column() {
            this.FieldLabel($r('app.string.label_task_title'))
            TextInput({ text: this.title, placeholder: $r('app.string.placeholder_task_title') })
              .maxLength(MAX_TITLE_LENGTH)
              .height($r('app.float.height_input'))
              .onChange((value: string) => {
                this.title = value;
                this.scheduleDraftSave();
              })
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_estimated'))
            // 两种录入方式共用这一段；切模式不销毁本 Column，只换下面的分支
            this.EstimateModeChips()

            if (this.estimateMode === EstimateMode.TARGET) {
              // ⚠️ 条件必须读 @State（estimateMode / targetMinutes），理由同下方原注释：
              // 普通成员不参与依赖追踪，首帧求值一次就永远定格。
              this.TargetTimeRow()

              if (this.targetMinutes > 0) {
                // 刻意不写「距现在约」：数字在选定时刻就固定，这句话几分钟后就是假的
                Text(durationText(this.targetMinutes))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.accent'))
                  .width('100%')
                  .margin({ top: $r('app.float.spacing_small') })
              }
            } else {
              TextInput({ text: this.estimatedText, placeholder: $r('app.string.label_estimated_hint') })
                .type(InputType.Number)
                // 上限 MAX_TARGET_MINUTES = 1440，正好 4 位；改上限时同步改这里
                .maxLength(4)
                .height($r('app.float.height_input'))
                .onChange((value: string) => {
                  if (value === this.appliedSuggestion) {
                    // 这次回调是上面那次程序化赋值回传的，不是用户手打，不能当作新基准
                    this.appliedSuggestion = '';
                    // 「用这个数」也是一次估时变更（值可能真的变了），目标随估时一起失效
                    this.invalidateTargetIfEstimateChanged(value);
                    return;
                  }
                  this.estimatedText = value;
                  // 原先按目标时刻算出的数已不代表那个目标
                  this.invalidateTargetIfEstimateChanged(value);
                  // 用户亲手改了估时，针对旧建议做过的那次表态就不再成立了
                  this.resetCoachChoice();
                  // 手打的每一个数都是新的基准，建议随之重算
                  this.baseMinutes = this.parseMinutes();
                  this.refreshBias();
                  this.scheduleDraftSave();
                })
              this.QuickMinutes()
              // ⚠️ 这个条件必须读 @State（parseMinutes 读的是 estimatedText），
              // **不能**写成 `if (this.baseMinutes > 0)`：baseMinutes 是普通成员，
              // 而 ArkUI 只对「条件里读到的 @State」做依赖追踪。条件读不到任何 @State 时
              // 这个 if 节点只在首帧求值一次 —— 首帧 baseMinutes 恒为 0，于是参考卡片
              // **永远不渲染**。实测症状：点「30分钟」后输入框变成 30、下面的换算文字
              // 也出现了，唯独参考卡片整块不见，编译器不报错。
              // 两者等价：baseMinutes 与 parseMinutes() 都由同一批事件写入（手输/快捷选项/载入）。
              if (this.parseMinutes() > 0) {
                // 把分钟数换算成「1小时30分钟」，用户不用自己心算
                Text(durationText(this.parseMinutes()))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.accent'))
                  .width('100%')
                  .margin({ top: $r('app.float.spacing_small') })

                // 有基准才谈得上参考。没填预估时不出卡片，表单保持干净
                this.BiasCard()
              }
            }
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_buffer'))
            TextInput({ text: this.bufferText, placeholder: $r('app.string.placeholder_buffer') })
              .type(InputType.Number)
              .maxLength(4)
              .height($r('app.float.height_input'))
              .onChange((value: string) => {
                this.bufferText = value;
                this.scheduleDraftSave();
              })
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_priority'))
            this.PriorityChips()
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_tags'))
            this.TagsChips()
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_plan_start'))
            this.PlanStartRow()
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_repeat'))
            this.RepeatChips()
            if (this.repeatRule !== RepeatRule.NONE) {
              this.RepeatEndRow()
            }
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_deadline'))
            this.DeadlineRow()
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Column() {
            this.FieldLabel($r('app.string.label_detail'))
            TextArea({ text: this.detail, placeholder: $r('app.string.placeholder_detail') })
              .height($r('app.float.height_textarea'))
              .onChange((value: string) => {
                this.detail = value;
                this.scheduleDraftSave();
              })
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_xlarge') })

          Button($r('app.string.action_save'))
            .width('100%')
            .height($r('app.float.height_button'))
            .onClick(() => {
              this.onSave();
            })
        }
        .width('100%')
        .padding($r('app.float.spacing_large'))
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))
      .align(Alignment.Top)
    }
    // 三态：编辑既有任务 / 补记到历史某天 / 今天新建。
    // 补记这一态不能省：入口按钮上写着「补记任务」，点进来标题却说「新建任务」，
    // 是全屏最显眼的一处自相矛盾。
    .title(this.taskId > 0 ? $r('app.string.edit_title_edit')
      : (this.createTime > 0 ? $r('app.string.edit_title_backfill') : $r('app.string.edit_title_new')))
    .onWillShow(() => {
      // 从标签管理页返回后刷新标签列表
      this.loadTags();
    })
    .onWillHide(() => {
      // 被盖住 / 切后台前落一次草稿
      this.flushDraftSave();
    })
  }
}
