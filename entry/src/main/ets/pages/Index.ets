import { BusinessError } from '@kit.BasicServicesKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import {
  calcDeviation,
  DayRange,
  dayRangeOf,
  formatDate,
  formatDateTime,
  isSameDay,
  shiftDays,
  shouldFollowToday,
  startOfDay
} from '../common/TimeUtil';
import {
  calcProgress,
  LIVE_TICK_MS,
  mostUrgentRunning,
  ProgressResult,
  ProgressStage
} from '../common/TaskProgress';
import { applyAutoStart, applyComplete, isArchiveDue, nextOccurrence } from '../common/TaskFlow';
import { nextUpcoming, UpcomingInfo, UpcomingKind } from '../common/Upcoming';
import { timelineTasks } from '../common/Timeline';
import { ANY_CATEGORY, BiasResult, BiasSample, estimateBias } from '../common/EstimateBias';
import { FinishPrediction, predictFinish } from '../common/EstimatePrediction';
import { resolveBias } from '../common/ReferenceClass';
import { computeStats, StatsResult } from '../common/TaskStats';
import {
  AUTO_ARCHIVE_OPTIONS,
  HOME_VIEW_BOARD,
  HOME_VIEW_LIST,
  HOME_VIEW_OPTIONS,
  HOME_VIEW_TIMELINE,
  parseBool,
  parseIntOrDefault,
  passcodeDigest,
  pickFromList,
  REMINDER_LEAD_OPTIONS,
  SettingKeys,
  THEME_DARK,
  THEME_LIGHT,
  THEME_OPTIONS,
  THEME_SYSTEM
} from '../common/AppSettings';
import { durationText, ratioText } from '../model/TaskConstants';
import { Task, TaskStatus } from '../model/Task';
import {
  ROUTE_BATCH,
  ROUTE_CALIBRATION,
  ROUTE_SEARCH,
  ROUTE_SETTINGS,
  ROUTE_STATS,
  ROUTE_TAGS,
  ROUTE_TASK_DETAIL,
  ROUTE_TASK_EDIT,
  ROUTE_TIMELINE,
  TaskRouteParam
} from '../model/RouteName';
import { HISTORY_LIMIT, TaskDao } from '../data/TaskDao';
import { SettingsDao } from '../data/SettingsDao';
import { TagDao } from '../data/TagDao';
import { TaskListItem } from '../views/TaskListItem';
import { TaskEditPage } from '../views/TaskEditPage';
import { TaskDetailPage } from '../views/TaskDetailPage';
import { StatsPage } from '../views/StatsPage';
import { SearchPage } from '../views/SearchPage';
import { TimelinePage } from '../views/TimelinePage';
import { BatchPage } from '../views/BatchPage';
import { TagManagePage } from '../views/TagManagePage';
import { SettingsPage } from '../views/SettingsPage';
import { CalibrationPage } from '../views/CalibrationPage';

const TAG: string = 'Index';

/**
 * 首页：今日任务列表 + 进行中任务的实时进度卡片。
 *
 * 路由用 Navigation + NavPathStack + NavDestination（SDK 推荐方案），不用 router。
 * pathStack 是**普通成员而不是 @State** —— Navigation 需要的是栈对象本身，
 * 加 @State 只会让整个栈参与无谓的依赖追踪。
 */
@Entry
@Component
struct Index {
  private pathStack: NavPathStack = new NavPathStack();
  @State tasks: Task[] = [];
  /** 首次查询完成前不显示空状态，否则会先闪一下「今天还没有任务」 */
  @State loaded: boolean = false;
  /** 竞态令牌：两次快速刷新会并发两次查询，后返回的未必是最新的 */
  private loadToken: number = 0;

  /**
   * 实时钟。**这里是全页唯一的时间来源**，卡片里所有「已用/还剩」都必须读它。
   *
   * ⚠️ 绝不能在 @Builder 里直接写 `Date.now()`：那样这次渲染就没有读到任何 @State，
   * ArkUI 的依赖追踪断掉，卡片会永久停在首帧。这与 TaskEditPage 上那个
   * `if (this.baseMinutes > 0)` 是同一类 bug —— 当时参考卡片整块不渲染，编译器不报错。
   */
  @State tick: number = 0;

  /**
   * 正在浏览的那一天的**本地零点**。翻到历史上的某天时，这里就是那天的 00:00。
   *
   * 存零点而不是「任意一个该天内的时刻」：让状态本身是规范形式，比较与展示都能直接用，
   * 也避免「同一天的两个不同锚点被当成两天」。
   *
   * ⚠️ 初始化必须晚于 this.tick = Date.now()（见 aboutToAppear）：留 0 的话首次查询
   * 会拿 1970-01-01 去查，首页空白且没有任何报错。
   */
  @State selectedDayStart: number = 0;
  /** 计时器句柄，-1 表示没开。setInterval 返回的 id 从 0 起，所以哨兵不能用 0 */
  private tickerId: number = -1;
  /** 只有页面可见时才允许开表，避免 reload 在页面隐藏后回来又把表点着 */
  private visible: boolean = false;

  /**
   * 已经被用户「知道了」的那条提示，形如 `任务id:阶段:预估分钟`。
   *
   * 只存内存、不落库：重启后再提醒一次是可接受的（任务确实还超着），
   * 而为它加一列 + 写一次迁移不值得。
   *
   * 必须是 @State —— 普通成员的话点「知道了」界面不会刷新，提示不会消失。
   */
  @State ackedKey: string = '';

  // ---- 从设置表读入的偏好（异步载入；默认值与 SettingsPage 一致） ----
  @State autoStartEnabled: boolean = false;
  @State autoArchiveDays: number = -1;
  @State reminderLead: number = 5;
  @State homeView: string = HOME_VIEW_LIST;
  @State lockHash: string = '';
  /** 是否显示锁屏遮罩（应用启动时若设置过口令则为 true） */
  @State locked: boolean = false;
  @State lockInput: string = '';
  /** 已完成且有计时的历史样本，用来给进行中任务预测完成时刻 */
  @State biasSamples: BiasSample[] = [];
  /** 首次启动需要先同意隐私政策（未同意时盖在最上层，不可绕过） */
  @State privacyConsentNeeded: boolean = false;
  /** 是否展开完整隐私政策正文 */
  @State showPolicyText: boolean = false;
  /** 同意隐私政策后首次进入，展示一次功能介绍（突出不是普通待办） */
  @State welcomeNeeded: boolean = false;
  /** 偏好是否已加载过：区分「冷启动该上锁」与「刚从设置页改完返回」 */
  private prefsLoaded: boolean = false;

  aboutToAppear(): void {
    // 先给 tick 一个真实值：留 0 的话首帧 now=0，算出的已用时间是负的（会被夹到 0），
    // 卡片会先闪一下「已用 0 分钟」
    this.tick = Date.now();
    // 顺序不能颠倒：reload 依赖 selectedDayStart 已经指向今天
    this.selectedDayStart = startOfDay(this.tick);
    this.loadPreferences();
    this.loadBiasSamples();
  }

  private loadBiasSamples(): void {
    TaskDao.queryCompletedDurations(HISTORY_LIMIT)
      .then((samples: BiasSample[]) => {
        this.biasSamples = samples;
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `load bias samples failed: ${err.code} ${err.message}`);
      });
  }

  /** 读主题 / 自动开始 / 自动归档 / 开始提醒提前量 / 应用锁口令，然后刷新列表 */
  private loadPreferences(): void {
    const keys: string[] = [
      SettingKeys.THEME, SettingKeys.AUTO_START, SettingKeys.AUTO_ARCHIVE_DAYS,
      SettingKeys.REMINDER_LEAD, SettingKeys.LOCK_HASH, SettingKeys.HOME_VIEW,
      SettingKeys.PRIVACY_AGREED, SettingKeys.WELCOME_SEEN
    ];
    const firstLoad: boolean = !this.prefsLoaded;
    SettingsDao.getMany(keys)
      .then((v: string[]) => {
        this.applyTheme(pickFromList<string>(v[0].length > 0 ? v[0] : THEME_SYSTEM,
          THEME_OPTIONS, THEME_SYSTEM));
        this.autoStartEnabled = parseBool(v[1], false);
        this.autoArchiveDays = pickFromList<number>(parseIntOrDefault(v[2], -1),
          AUTO_ARCHIVE_OPTIONS, -1);
        this.reminderLead = pickFromList<number>(parseIntOrDefault(v[3], 5),
          REMINDER_LEAD_OPTIONS, 5);
        this.lockHash = v[4];
        this.homeView = pickFromList<string>(v[5].length > 0 ? v[5] : HOME_VIEW_LIST,
          HOME_VIEW_OPTIONS, HOME_VIEW_LIST);
        if (firstLoad && this.lockHash.length > 0) {
          this.locked = true;
        }
        if (firstLoad && v[6] !== '1') {
          // 首次启动（或从未同意过）：先弹隐私政策，不能直接进主界面
          this.privacyConsentNeeded = true;
        } else if (firstLoad && v[7] !== '1') {
          this.welcomeNeeded = true;
        }
        this.prefsLoaded = true;
        this.reload();
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `load preferences failed: ${err.code} ${err.message}`);
        this.prefsLoaded = true;
        this.reload();
      });
  }

  private applyTheme(theme: string): void {
    try {
      const ctx: Context | undefined = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return;
      }
      let mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      if (theme === THEME_LIGHT) {
        mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
      } else if (theme === THEME_DARK) {
        mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      }
      ctx.getApplicationContext().setColorMode(mode);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.warn(TAG, `setColorMode failed: ${e.code} ${e.message}`);
    }
  }

  /** 列表回来之后套用自动化：到点自动开始、到期自动归档（改了的任务写回库） */
  private applyAutomation(rows: Task[], now: number): Task[] {
    for (const task of rows) {
      let changed: boolean = false;
      if (this.autoStartEnabled && applyAutoStart(task, now)) {
        changed = true;
      }
      if (this.autoArchiveDays >= 0 && isArchiveDue(task, now, this.autoArchiveDays)) {
        task.archived = true;
        changed = true;
      }
      if (changed) {
        TaskDao.update(task).catch((err: BusinessError) => {
          Logger.error(TAG, `automation update task ${task.id} failed: ${err.code} ${err.message}`);
        });
      }
    }
    return rows;
  }

  private tryUnlock(): void {
    if (passcodeDigest(this.lockInput) === this.lockHash) {
      this.locked = false;
      this.lockInput = '';
    } else {
      showToast(this.getUIContext(), $r('app.string.toast_lock_wrong'));
    }
  }

  /** 同意隐私政策：记录标记并继续（首次进入再接功能介绍） */
  private agreePrivacy(): void {
    this.privacyConsentNeeded = false;
    this.showPolicyText = false;
    SettingsDao.set(SettingKeys.PRIVACY_AGREED, '1').catch((err: BusinessError) => {
      Logger.warn(TAG, `save privacy agreed failed: ${err.code} ${err.message}`);
    });
    SettingsDao.get(SettingKeys.WELCOME_SEEN)
      .then((seen: string) => {
        if (seen !== '1') {
          this.welcomeNeeded = true;
        }
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `read welcome seen failed: ${err.code} ${err.message}`);
      });
  }

  /** 不同意隐私政策：提示后退出应用（不进入主界面） */
  private declinePrivacy(): void {
    showToast(this.getUIContext(), $r('app.string.privacy_need_agree'));
    try {
      const ctx: Context | undefined = this.getUIContext().getHostContext();
      if (ctx !== undefined) {
        const abilityCtx: common.UIAbilityContext = ctx as common.UIAbilityContext;
        abilityCtx.terminateSelf().catch((err: BusinessError) => {
          Logger.warn(TAG, `terminateSelf failed: ${err.code} ${err.message}`);
        });
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.warn(TAG, `declinePrivacy failed: ${e.code} ${e.message}`);
    }
  }

  private finishWelcome(): void {
    this.welcomeNeeded = false;
    SettingsDao.set(SettingKeys.WELCOME_SEEN, '1').catch((err: BusinessError) => {
      Logger.warn(TAG, `save welcome seen failed: ${err.code} ${err.message}`);
    });
  }

  aboutToDisappear(): void {
    this.visible = false;
    this.stopTicker();
  }

  /** @Entry 页面才有页面生命周期；计时器只在页面可见时走 */
  onPageShow(): void {
    const now: number = Date.now();
    const followToday: boolean = shouldFollowToday(this.selectedDayStart, this.tick, now);
    this.visible = true;
    this.tick = now;
    if (followToday) {
      // 离开时在看今天，回来已经跨过零点：首页要跟着回到新的今天并重查。
      // 不这么做的话 isToday() 会变假，计时表被停掉，正在进行的任务看起来像冻结在昨天。
      this.selectedDayStart = startOfDay(now);
      this.reload();
      return;
    }
    this.syncTicker();
  }

  onPageHide(): void {
    this.visible = false;
    // 切后台就停表：一个每 30 秒醒一次的定时器在用户看不见的时候只会白耗电
    this.stopTicker();
  }

  // ---------- 日期浏览 ----------

  /**
   * 当前看的是不是今天。
   *
   * ⚠️ 比较对象是 **this.tick**，不是 Date.now()。tick 是全页唯一的时间来源（见它的注释），
   * 在这里另读一次时钟会让「跨零点」这件事在页面的不同位置得出不同答案。
   */
  private isToday(): boolean {
    return isSameDay(this.selectedDayStart, this.tick);
  }

  /** 下一天是否可以翻：不允许翻到未来 */
  private canGoNextDay(): boolean {
    return !this.isToday();
  }

  private goPrevDay(): void {
    this.selectedDayStart = startOfDay(shiftDays(this.selectedDayStart, -1));
    this.reload();
  }

  private goNextDay(): void {
    if (!this.canGoNextDay()) {
      return;
    }
    this.selectedDayStart = startOfDay(shiftDays(this.selectedDayStart, 1));
    this.reload();
  }

  private goToday(): void {
    // 事件回调里读时钟是允许的（约束只针对 build() 与 @Builder）。
    // 这里必须重读：在历史日停留时 ticker 是停的，this.tick 可能已经停在几个小时前，
    // 拿它去算「今天」在跨过零点后会得到昨天。
    this.tick = Date.now();
    this.selectedDayStart = startOfDay(this.tick);
    this.reload();
  }

  private reload(): void {
    const token: number = ++this.loadToken;
    // 每次刷新都重新对钟：没有进行中任务时计时表是停的，tick 会停在很久以前，
    // 「即将开始」提示用的就是这个 tick，不及时更新会把已经过去的时刻说成「几分钟后」。
    this.tick = Date.now();
    const range: DayRange = dayRangeOf(this.selectedDayStart);
    // 第三个参数只对「今天」为真：未完成的跨天任务不能从今天的列表里消失，
    // 但它们不该出现在任何一个历史日上（否则每一天都会列出全部未完成任务）
    TaskDao.queryByDay(range.start, range.end, this.isToday())
      .then((rows: Task[]) => {
        if (token !== this.loadToken) {
          return;
        }
        this.tasks = this.applyAutomation(rows, Date.now());
        this.loaded = true;
        // 建议/预测依赖历史样本；任务变化后顺便刷新一次样本
        this.loadBiasSamples();
        // 用户从详情页点「开始」再返回时，进行中的任务是在这次 reload 之后才出现的。
        // 只在 onPageShow 里判断会漏掉这一路，导致卡片要等下次切页面才出来。
        this.syncTicker();
      })
      .catch((err: BusinessError) => {
        if (token !== this.loadToken) {
          return;
        }
        this.loaded = true;
        Logger.error(TAG, `queryByDay failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
        // 查询失败也必须过一遍表。翻到历史日时若这次查询恰好失败，上面那份
        // 「今天有任务在跑」的旧状态会让定时器继续每 30 秒醒一次。
        // 停表只看 isToday()、不看这次查到的行，所以这里拿旧 tasks 判断是安全的。
        this.syncTicker();
      });
  }

  // ---------- 计时器 ----------

  private hasRunningTask(): boolean {
    for (const task of this.tasks) {
      if (task.status === TaskStatus.IN_PROGRESS) {
        return true;
      }
    }
    return false;
  }

  /**
   * 可见 + 看的是今天 + 有进行中的任务，才该有表在走。任一条件不满足都停表。
   *
   * 历史日必须停表，两个理由：那个每 30 秒醒一次的定时器在回溯场景下只是白耗电；
   * 而且历史日的列表里可能含「那天创建、至今没做完」的任务，让表继续走会给人一种
   * 界面在「实时」跟踪一个过去时刻的错觉 —— 它不是。
   */
  private syncTicker(): void {
    if (this.visible && this.isToday() && this.hasRunningTask()) {
      this.startTicker();
    } else {
      this.stopTicker();
    }
  }

  private startTicker(): void {
    // 幂等。onPageShow 和 reload 都会调到这里，重复开表会丢掉前一个句柄、再也停不掉
    if (this.tickerId !== -1) {
      return;
    }
    this.tickerId = setInterval(() => {
      // 整个 tick 里只做这一件事：不查库、不算偏差结论。
      // 每 30 秒发一次查询既没必要，也会让列表看起来在闪。
      const now: number = Date.now();
      if (shouldFollowToday(this.selectedDayStart, this.tick, now)) {
        // 前台停留跨过零点：与 onPageShow 同一条规则，跟着回到新的今天
        this.tick = now;
        this.selectedDayStart = startOfDay(now);
        this.reload();
        return;
      }
      this.tick = now;
    }, LIVE_TICK_MS);
  }

  private stopTicker(): void {
    if (this.tickerId === -1) {
      return;
    }
    clearInterval(this.tickerId);
    // 必须复位成哨兵：留着旧句柄的话下一次 startTicker 会因为「已经开着」直接 return，
    // 表就再也起不来了
    this.tickerId = -1;
  }

  // ---------- 进行中卡片的数据 ----------

  /**
   * 卡片要展示的那一个任务。同时有多个进行中任务时只呈现**最该注意的**那个
   * （已用/预计 比值最大），其余仍在下面的列表里以「进行中」可见。
   */
  private focusTask(): Task | null {
    return mostUrgentRunning(this.tasks, this.tick);
  }

  /** 卡片标题。没有焦点任务时给空串，让渲染路径不需要处理 null */
  private focusTitle(): string {
    const task: Task | null = this.focusTask();
    return task === null ? '' : task.title;
  }

  private focusProgress(): ProgressResult {
    const task: Task | null = this.focusTask();
    if (task === null) {
      return new ProgressResult(ProgressStage.NO_BASELINE, 0, 0, 0);
    }
    return calcProgress(task.estimatedMinutes, task.actualStartTime, this.tick);
  }

  /** 时钟回拨：算不出可信的已用/剩余，卡片上要换成原因说明而不是一条 0% 的进度条 */
  private focusClockBackward(): boolean {
    return this.focusProgress().stage === ProgressStage.CLOCK_BACKWARD;
  }

  private focusHasBaseline(): boolean {
    const stage: ProgressStage = this.focusProgress().stage;
    return stage !== ProgressStage.NO_BASELINE && stage !== ProgressStage.CLOCK_BACKWARD;
  }

  /** 首页列表显示的任务：今天隐藏已归档的；历史日保留（归档后仍可回溯） */
  private visibleTasks(): Task[] {
    if (!this.isToday()) {
      return this.tasks;
    }
    const out: Task[] = [];
    for (const task of this.tasks) {
      if (!task.archived) {
        out.push(task);
      }
    }
    return out;
  }

  private boardStats(): StatsResult {
    return computeStats(this.visibleTasks());
  }

  /** 首页「时间轴」展示模式下按时间排好的任务 */
  private homeTimelineTasks(): Task[] {
    const range: DayRange = dayRangeOf(this.selectedDayStart);
    return timelineTasks(this.visibleTasks(), range.start, range.end);
  }

  private homeTimeLabel(task: Task): string {
    if (task.planStartTime <= 0) {
      return '';
    }
    const full: string = formatDateTime(task.planStartTime);
    return full.length >= 16 ? full.substring(11, 16) : full;
  }

  private upcomingInfo(): UpcomingInfo | null {
    return nextUpcoming(this.tasks, this.tick, this.reminderLead);
  }

  private upcomingKind(): number {
    const info: UpcomingInfo | null = this.upcomingInfo();
    return info === null ? -1 : info.kind;
  }

  private upcomingTitle(): string {
    const info: UpcomingInfo | null = this.upcomingInfo();
    return info === null ? '' : info.task.title;
  }

  private upcomingMinutes(): number {
    const info: UpcomingInfo | null = this.upcomingInfo();
    return info === null ? 0 : info.minutesLeft;
  }

  /** 给首页焦点任务预测完成时刻：个人历史够用就用个人倍率，否则用通用起步参考 */
  private focusPrediction(): FinishPrediction | null {
    const task: Task | null = this.focusTask();
    if (task === null) {
      return null;
    }
    const resolved = resolveBias(this.biasSamples, task.categoryId);
    return predictFinish(task.actualStartTime, task.estimatedMinutes, resolved.result);
  }

  private focusForecastPrefix(): Resource {
    const task: Task | null = this.focusTask();
    if (task !== null && resolveBias(this.biasSamples, task.categoryId).personal) {
      return $r('app.string.forecast_prefix_personal');
    }
    return $r('app.string.forecast_prefix_prior');
  }

  private focusForecastTime(): string {
    const p: FinishPrediction | null = this.focusPrediction();
    if (p === null) {
      return '';
    }
    const full: string = formatDateTime(p.predictedEnd);
    return full.length >= 16 ? full.substring(11, 16) : full;
  }

  private focusForecastDelta(): Resource {
    const p: FinishPrediction | null = this.focusPrediction();
    if (p === null || p.deltaMinutes === 0) {
      return $r('app.string.forecast_same');
    }
    if (p.deltaMinutes > 0) {
      return $r('app.string.forecast_late', p.deltaMinutes);
    }
    return $r('app.string.forecast_early', Math.abs(p.deltaMinutes));
  }

  private overallBias(): BiasResult {
    return estimateBias(this.biasSamples, ANY_CATEGORY);
  }

  private overallBiasReady(): boolean {
    return this.overallBias().ready;
  }

  private overallBiasTenths(): number {
    return Math.round(this.overallBias().medianRatio * 10);
  }

  private overallBiasSamples(): number {
    return this.overallBias().sampleCount;
  }

  private focusIsOver(): boolean {
    return this.focusProgress().stage === ProgressStage.OVER;
  }

  private focusPercent(): number {
    return this.focusProgress().percent;
  }

  private focusElapsedMinutes(): number {
    return this.focusProgress().elapsedMinutes;
  }

  /** 恒 ≥ 1：距离预估时长还有多少分钟；超时后由 focusOverMinutes 表达 */
  private focusRemainingMinutes(): number {
    return this.focusProgress().remainingMinutes;
  }

  /** 超时多少分钟，恒 ≥ 0 */
  private focusOverMinutes(): number {
    return Math.abs(this.focusProgress().remainingMinutes);
  }

  // ---------- 80% / 100% 纠偏提示 ----------

  /**
   * 提示的身份。空的表示此刻不该有提示。
   *
   * 含 stage：80% 确认过之后，100% 还要再说一次（两个时点是两次独立介入）。
   * 含 estimatedMinutes：用户把预估改大之后要重新武装 —— 否则「15 分钟改成 2 小时」
   * 之后这个任务再也不会提醒，而他恰恰刚表达了「我打算做得更久」。
   */
  private promptKey(): string {
    const task: Task | null = this.focusTask();
    const stage: ProgressStage = this.focusProgress().stage;
    if (task === null) {
      return '';
    }
    if (stage !== ProgressStage.NEAR_LIMIT && stage !== ProgressStage.OVER) {
      return '';
    }
    return `${task.id}:${stage}:${task.estimatedMinutes}`;
  }

  private promptVisible(): boolean {
    const key: string = this.promptKey();
    return key.length > 0 && key !== this.ackedKey;
  }

  private promptText(): Resource {
    return this.focusIsOver()
      ? $r('app.string.progress_prompt_over')
      : $r('app.string.progress_prompt_near');
  }

  private promptColor(): Resource {
    return this.focusIsOver() ? $r('app.color.deviation_over') : $r('app.color.accent');
  }

  private acknowledgePrompt(): void {
    this.ackedKey = this.promptKey();
  }

  // ---------- 卡片上的动作 ----------

  private openFocusDetail(): void {
    const task: Task | null = this.focusTask();
    if (task !== null) {
      this.openDetail(task.id);
    }
  }

  /**
   * 卡片上直接完成。
   *
   * ⚠️ 这里刻意**没有**「改成 X 分钟」这类按钮。那等于让我们替用户改写他填的
   * estimatedMinutes，而「预估 vs 实际」的落差是这个应用唯一的学习信号 ——
   * 抹掉它，估时校准就成了空转。想改预估请用户自己进详情页/编辑页改，
   * 那是他的判断，不是我们替他抹账。
   */
  private completeFocusTask(): void {
    const task: Task | null = this.focusTask();
    if (task === null) {
      return;
    }
    // 守卫在 TaskFlow 里：已完成的任务返回 false，不落库也不刷新，
    // 避免「连点两下把结束时间推后」这类静默错误
    const now: number = Date.now();
    if (!applyComplete(task, now)) {
      return;
    }
    const next: Task | null = nextOccurrence(task, now);
    TaskDao.update(task)
      .then(() => {
        if (next !== null) {
          TaskDao.insert(next)
            .then((rowId: number) => {
              TagDao.copyTaskTags(task.id, rowId).catch((e: BusinessError) => {
                Logger.warn(TAG, `copy tags to next occurrence failed: ${e.code} ${e.message}`);
              });
              this.reload();
            })
            .catch((e: BusinessError) => {
              Logger.error(TAG, `insert next occurrence failed: ${e.code} ${e.message}`);
              this.reload();
            });
          return;
        }
        this.reload();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `complete task ${task.id} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
        // 失败时刚才那次内存改动必须撤回。reload 会用库里的真值整体替换 this.tasks，
        // 否则界面显示「已完成」、库里还是「进行中」，用户下次进来才发现它变回去了。
        this.reload();
      });
  }

  /**
   * ForEach 的 key 必须由**被渲染的字段**派生，只用 id 会因行复用而不刷新。
   * 代价是任意字段变化都会重建该行 —— 本期编辑都在独立页面，无害；
   * 但这也意味着日后不能加行内标题编辑（每次按键都会重建并丢焦点）。
   *
   * 注意这里**不能**把 this.tick 拼进来：那会让每次计时跳动都重建全部列表行，
   * 而实时数字本来就只在卡片里显示（卡片在 ForEach 之外，自己读 tick）。
   */
  private keyOf(task: Task): string {
    return `${task.id}:${task.status}:${task.title}:${task.estimatedMinutes}:${task.priority}:`
      + `${task.actualStartTime}:${task.actualEndTime}:${task.deadline}:${task.pinned}:${task.starred}`;
  }

  private openDetail(taskId: number): void {
    this.pathStack.pushPathByName(ROUTE_TASK_DETAIL, new TaskRouteParam(taskId));
  }

  private openNewTask(): void {
    // taskId = 0 表示新建；createTime 用默认的 0（此刻），任务落在今天
    this.pathStack.pushPathByName(ROUTE_TASK_EDIT, new TaskRouteParam(0));
  }

  /**
   * 补记：翻到历史日后新建的任务要归属**正在浏览的那一天**。
   *
   * 传 selectedDayStart（那天的本地零点）而不是「此刻」—— 零点必然落在 dayRangeOf
   * 算出的 [那天, 次日) 区间内，于是 queryByDay 的「创建于该日」分支一定命中。
   * 在事件回调里读 @State 是允许的（约束只针对 build() 与 @Builder），
   * 读到的一定是用户按下按钮那一刻正在看的那一天。
   *
   * ⚠️ 已知且**接受**的后果：这条任务状态是待开始，因此**也会出现在「今天」的列表里**
   * （QUERY_TODAY_SQL 额外 OR status IN (0,1)：未完成的跨天任务不从今天的列表消失）。
   * 这是既有规则的自然延伸，不是 bug；要记实际耗时就再走详情页的「记录实际用时」。
   */
  private openBackfillTask(): void {
    this.pathStack.pushPathByName(ROUTE_TASK_EDIT, new TaskRouteParam(0, this.selectedDayStart));
  }

  /**
   * 统计页。它**不读任何路由参数**（时间窗口是页内状态），但仍旧传一个 TaskRouteParam：
   * PageMap 的第二个形参声明成了 TaskRouteParam，传别的类型过不了编译，
   * 而为一个空参数新造一个类不如复用现成的（详情页路由也复用同一个类、同样不读它）。
   */
  private openStats(): void {
    this.pathStack.pushPathByName(ROUTE_STATS, new TaskRouteParam(0));
  }

  /**
   * 搜索页。与统计页同理：它**不读任何路由参数**（时间窗、关键词、三个筛选维度
   * 都是页内状态），传一个 TaskRouteParam 只是为了让 PageMap 的签名对得上。
   *
   * 与统计页的差别只有一个：搜索页要往详情页压栈，所以它收 pathStack，
   * 而统计页连 pathStack 都不收。
   */
  private openSearch(): void {
    this.pathStack.pushPathByName(ROUTE_SEARCH, new TaskRouteParam(0));
  }

  private openTimeline(): void {
    this.pathStack.pushPathByName(ROUTE_TIMELINE, new TaskRouteParam(0));
  }

  private openBatch(): void {
    this.pathStack.pushPathByName(ROUTE_BATCH, new TaskRouteParam(0));
  }

  private openTags(): void {
    this.pathStack.pushPathByName(ROUTE_TAGS, new TaskRouteParam(0));
  }

  private openSettings(): void {
    this.pathStack.pushPathByName(ROUTE_SETTINGS, new TaskRouteParam(0));
  }

  private openCalibration(): void {
    this.pathStack.pushPathByName(ROUTE_CALIBRATION, new TaskRouteParam(0));
  }

  /**
   * 路由表。每个分支必须只有一个根节点，且**不能给这些自定义组件挂任何属性或事件**
   * （官方 navDestination 文档：否则只会显示空白内容）。
   *
   * param 声明成 TaskRouteParam 而不是 unknown：ArkTS 的 arkts-no-any-unknown 规则
   * 禁止在代码里出现 unknown，而 navDestination 的文档明确说明「unknown 可以替换成
   * 用户自定义类型」，所以这里直接用具体类型。instanceof 守卫保留 —— 声明类型不影响
   * 运行时判断，万一有别的调用方传了别的参数，宁可什么都不渲染也不要崩。
   *
   * 刷新机制刻意不用 NavPathStack 的 onPop 回调：它只在 pop(result) 带结果时触发，
   * 系统返回手势调的是无参 pop()，会静默漏刷新。改为把回调作为组件构造参数直接传给目标页，
   * 这样任何退出路径都能刷新，也不需要 @State/@Prop/@Link/@Watch 之外的装饰器。
   */
  @Builder
  PageMap(name: string, param: TaskRouteParam) {
    if (name === ROUTE_TASK_EDIT && param instanceof TaskRouteParam) {
      TaskEditPage({
        taskId: param.taskId,
        // 详情页路由共用这个类，它不读这个字段；今天新建时拿到的是 0。
        // 这里不必担心「@Builder 带参会按值传递、不重绘」：目标页是在压栈那一刻
        // 同步构造的，读的就是刚 new 出来的这个 param，不依赖后续重绘。
        createTime: param.createTime,
        pathStack: this.pathStack,
        onChanged: () => {
          this.reload();
        }
      })
    } else if (name === ROUTE_TASK_DETAIL && param instanceof TaskRouteParam) {
      TaskDetailPage({
        taskId: param.taskId,
        pathStack: this.pathStack,
        onChanged: () => {
          this.reload();
        }
      })
    } else if (name === ROUTE_STATS) {
      // 不判 instanceof：这一支根本不读 param。传进来的那个 TaskRouteParam
      // 只是为了让签名对得上（见 openStats 的注释）。
      //
      // 不传 pathStack、也不传 onChanged —— 统计页都收不到、也不需要：
      // 它不往任何地方压栈，数据由它自己在 onWillShow 里刷新；
      // 反过来首页列表由首页自己的 onPageShow/reload 刷新，两页互不依赖。
      StatsPage()
    } else if (name === ROUTE_SEARCH) {
      // 同样不判 instanceof：这一支也不读 param（见 openSearch 的注释）。
      //
      // 与统计页唯一的区别：搜索页要往详情页压栈，所以必须拿到 pathStack。
      // 仍不传 onChanged —— 详情页/编辑页由本 PageMap 构造，它们的 onChanged
      // 本来就调 this.reload()，与是谁压的栈无关，搜索页自己那条刷新链是自足的
      // （它靠 onWillShow 自查，见 SearchPage 的注释）。
      SearchPage({ pathStack: this.pathStack })
    } else if (name === ROUTE_TIMELINE) {
      TimelinePage({
        pathStack: this.pathStack,
        onChanged: () => {
          this.reload();
        }
      })
    } else if (name === ROUTE_BATCH) {
      BatchPage({
        onChanged: () => {
          this.reload();
        }
      })
    } else if (name === ROUTE_TAGS) {
      TagManagePage()
    } else if (name === ROUTE_SETTINGS) {
      SettingsPage({
        onChanged: () => {
          this.loadPreferences();
        }
      })
    } else if (name === ROUTE_CALIBRATION) {
      CalibrationPage()
    }
  }

  /**
   * 空状态。文案按「今天 / 历史日」分支 —— 历史日说「今天还没有任务」是直接说错话。
   * 两个分支都给引导语：今天的是「新建」，历史日的是「补记」——
   * 后者确实会落在正在看的这一天，所以在这里说得通（原先不显示引导，
   * 理由是「在回溯场景下劝人新建毫无意义」，补记把这个理由消掉了）。
   *
   * ⚠️ 无参数 @Builder，在函数体里读 this.isToday()（理由见 RunningCard 的注释）
   */
  @Builder
  EmptyState() {
    Column() {
      Text(this.isToday() ? $r('app.string.home_empty') : $r('app.string.history_empty'))
        .fontSize($r('app.float.font_subtitle'))
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: $r('app.float.spacing_small') })
      if (this.isToday()) {
        Text($r('app.string.home_empty_hint'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_tertiary'))
          .textAlign(TextAlign.Center)
      } else {
        Text($r('app.string.history_empty_hint'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_tertiary'))
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 日期条中间那行字：今天说「今日」，其余日子给 YYYY-MM-DD */
  private dayLabel(): ResourceStr {
    return this.isToday() ? $r('app.string.home_title') : formatDate(this.selectedDayStart);
  }

  /**
   * 顶部日期切换条，挂在 Navigation 的 title 区（.title 收 CustomBuilder，@since 8）。
   *
   * 它取代了写死的 .title($r('app.string.home_title'))：标题写死「今日」的话，
   * 翻到历史日会明目张胆地说错话。
   *
   * ⚠️ 无参数 @Builder。带参数会按值传递，翻日期时这里不会重绘 —— 症状是列表变了、
   * 日期标签却停在原处（本项目在 TaskDetailPage.MetricColumn 上吃过一次同类亏）。
   * ⚠️ 间距只用 .margin()/.padding()：Row/Column 的 space 收不了 $r() 资源。
   */
  @Builder
  DaySwitcher() {
    Row() {
      Text($r('app.string.day_prev'))
        .fontSize($r('app.float.font_title'))
        .fontColor($r('app.color.accent'))
        .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.goPrevDay();
        })

      Column() {
        Text(this.dayLabel())
          .fontSize($r('app.float.font_subtitle'))
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
        if (!this.isToday()) {
          Text($r('app.string.action_back_to_today'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.accent'))
            .margin({ top: $r('app.float.spacing_xsmall') })
            .onClick(() => {
              this.goToday();
            })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)

      // 未来不可翻：今天时这个箭头置灰且不可点
      Text($r('app.string.day_next'))
        .fontSize($r('app.float.font_title'))
        .fontColor(this.canGoNextDay() ? $r('app.color.accent') : $r('app.color.text_tertiary'))
        .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
        .enabled(this.canGoNextDay())
        .onClick(() => {
          this.goNextDay();
        })

      // 搜索入口。与统计同理放在标题栏：它是「跨所有日期找一条任务」，跟正在浏览哪一天
      // 无关 —— 需求文档 三.3 明确要「检索历史/当日任务」，而首页的列表被
      // selectedDayStart 钉死在一天上，翻日期只能一天一天翻，所以它必须是一个独立页。
      // 排在统计左边：两个入口都靠右，日期列是 layoutWeight(1)，宽度不够时由日期让位。
      Text($r('app.string.search_title'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openSearch();
        })

      // 统计入口。放在标题栏最右侧而不是底部按钮区：底部那两个按钮是「对这一天做什么」，
      // 而统计是「看一段时间的汇总」，跟正在浏览哪一天无关，混在一起会让人以为它只统计当天。
      // 日期列是 layoutWeight(1)，宽度不够时由它让位，日期会截断但两个箭头和这个入口不会被挤走。
      Text($r('app.string.stats_title'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ left: $r('app.float.spacing_medium'), right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openStats();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  /**
   * 进行中任务的实时卡片。
   *
   * ⚠️ 无参数的 @Builder，理由见 TaskDetailPage.MetricRow 上方那段注释：
   * 带参数的 @Builder 按值传递，状态变化不会引起内部重绘。
   *
   * ⚠️ 必须挂在 ForEach **之外**。列表行 TaskListItem 收的是 @Prop 基本类型，
   * 而 ForEach 的 key 由渲染字段派生 —— 一个只变了 this.tick 的标量刷新，
   * 依赖追踪不会经过那些 key 没变的行，新的分钟数推不进去。
   * 卡片直接挂在 Column 下、自己读 this.tick，才能每跳一次就重绘。
   */
  @Builder
  RunningCard() {
    Column() {
      // 可点区只包内容。下面那块提示与按钮刻意做成它的**兄弟节点**而不是子节点：
      // ArkUI 的点击事件会不会冒泡到祖先节点我不想凭记忆下注，
      // 结构上错开就完全不用赌，也不会出现「点完成顺手跳进详情页」。
      Column() {
        Row() {
          Text($r('app.string.status_in_progress'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.accent'))
            .backgroundColor($r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_small'),
              right: $r('app.float.spacing_small'),
              top: $r('app.float.spacing_xsmall'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .margin({ right: $r('app.float.spacing_small') })

          Text(this.focusTitle())
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 没点开始或没填预估就算不出进度。这时只显示标题，不画进度条 ——
        // 画一条恒为 0 的条比不画更糟：用户会读成「一点没动」，
        // 而事实是「这个任务算不出进度」，两者该说的话不一样。
        // 时钟回拨同理：数字不可信，改成一句原因（点开卡片进详情可重新计时）。
        if (this.focusClockBackward()) {
          Text($r('app.string.progress_clock_backward_hint'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.deviation_over'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_medium') })
        } else if (this.focusHasBaseline()) {
          Progress({ value: this.focusPercent(), total: 100, type: ProgressType.Linear })
            .color(this.focusIsOver() ? $r('app.color.deviation_over') : $r('app.color.accent'))
            .backgroundColor($r('app.color.tag_background'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_medium') })

          Row() {
            Text($r('app.string.progress_elapsed', this.focusElapsedMinutes()))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
              .margin({ right: $r('app.float.spacing_medium') })

            // 超时后不再说「还剩负数分钟」，换成正着说的「已超出」
            if (this.focusIsOver()) {
              Text($r('app.string.progress_over', this.focusOverMinutes()))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.deviation_over'))
            } else {
              Text($r('app.string.progress_remaining', this.focusRemainingMinutes()))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_secondary'))
            }
          }
          .width('100%')
          .margin({ top: $r('app.float.spacing_small') })

          // 按你历史节奏预测的完成时刻（样本不足时不显示）
          if (this.focusPrediction() !== null) {
            Column() {
              Row() {
                Text(this.focusForecastPrefix())
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.text_secondary'))
                Text(this.focusForecastTime())
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.accent'))
                  .margin({ left: $r('app.float.spacing_xsmall'), right: $r('app.float.spacing_xsmall') })
                Text($r('app.string.progress_forecast_suffix'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              Text(this.focusForecastDelta())
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .margin({ top: $r('app.float.spacing_xsmall') })
          }
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .onClick(() => {
        this.openFocusDetail();
      })

      if (this.promptVisible()) {
        Text(this.promptText())
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.promptColor())
          .width('100%')
          .margin({ top: $r('app.float.spacing_medium') })

        Row() {
          Button($r('app.string.action_complete'))
            .layoutWeight(1)
            .height($r('app.float.height_button'))
            .margin({ right: $r('app.float.spacing_medium') })
            .onClick(() => {
              this.completeFocusTask();
            })

          // 「知道了」只是把这条提示收起来，不动任何数据 —— 用户还在做，只是不想被念
          Button($r('app.string.progress_ack'))
            .layoutWeight(1)
            .height($r('app.float.height_button'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.acknowledgePrompt();
            })
        }
        .width('100%')
        .margin({ top: $r('app.float.spacing_medium') })
      }
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  /** 首页「数据看板」展示模式：把今天这批任务的完成情况/估时表现直接摊在首页 */
  @Builder
  HomeBoard() {
    Column() {
      Text($r('app.string.board_title'))
        .fontSize($r('app.float.font_subtitle'))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_medium') })

      Row() {
        Column() {
          Text($r('app.string.stats_done_on_time'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_secondary'))
          Text(this.boardStats().doneOnTimeCount.toString())
            .fontSize($r('app.float.font_title'))
            .fontColor($r('app.color.deviation_under'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Column() {
          Text($r('app.string.stats_done_late'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_secondary'))
          Text(this.boardStats().doneLateCount.toString())
            .fontSize($r('app.float.font_title'))
            .fontColor($r('app.color.deviation_over'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)

        Column() {
          Text($r('app.string.stats_unfinished'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_secondary'))
          Text(this.boardStats().unfinishedCount.toString())
            .fontSize($r('app.float.font_title'))
            .fontColor($r('app.color.text_tertiary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')

      Row() {
        Text($r('app.string.board_total_actual'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Text(durationText(this.boardStats().totalActualMinutes))
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .margin({ top: $r('app.float.spacing_medium') })

      Row() {
        Text($r('app.string.stats_estimation'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Text($r('app.string.stats_fraction', this.boardStats().accurateCount, this.boardStats().timedCount))
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .margin({ top: $r('app.float.spacing_small') })
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  /** 首页的时间轴展示模式（设置里可切换）：按预计开始时间排，显示时间列与时长 */
  @Builder
  HomeTimeline() {
    List() {
      ForEach(this.homeTimelineTasks(), (task: Task) => {
        ListItem() {
          Row() {
            if (task.planStartTime > 0) {
              Text(this.homeTimeLabel(task))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.accent'))
                .width('24%')
            } else {
              Text($r('app.string.timeline_unscheduled'))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_tertiary'))
                .width('24%')
            }
            Column() {
              Text(task.title)
                .fontSize($r('app.float.font_body'))
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(durationText(task.estimatedMinutes))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .margin({ top: $r('app.float.spacing_xsmall') })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.openDetail(task.id);
          })
        }
        .margin({ bottom: $r('app.float.spacing_small') })
      }, (task: Task) => `htl-${task.id}-${task.title}-${task.planStartTime}-${task.status}`)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  /** 首页估时校准条：让核心差异化在打开 App 第一眼就看得见 */
  @Builder
  HomeCalibration() {
    Row() {
      Column() {
        Text($r('app.string.home_calibration_title'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.accent'))
          .margin({ bottom: $r('app.float.spacing_xsmall') })
        if (this.overallBiasReady()) {
          Row() {
            Text($r('app.string.home_calibration_ready'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_primary'))
            Text(ratioText(this.overallBiasTenths()))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.accent'))
              .margin({ left: $r('app.float.spacing_xsmall') })
          }
          .width('100%')
          Text($r('app.string.home_calibration_basis', this.overallBiasSamples()))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: $r('app.float.spacing_xsmall') })
        } else {
          Text($r('app.string.home_calibration_empty'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text($r('app.string.home_calibration_view'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.accent'))
        .margin({ left: $r('app.float.spacing_small') })
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: $r('app.float.spacing_medium') })
    .onClick(() => {
      this.openCalibration();
    })
  }

  /** 即将开始 / 即将截止提示条（应用内提醒，不依赖系统通知） */
  @Builder
  UpcomingBanner() {
    if (this.upcomingInfo() !== null) {
      Row() {
        Text(this.upcomingKind() === UpcomingKind.START
          ? $r('app.string.reminder_upcoming_title') : $r('app.string.reminder_due_soon'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.accent'))
          .margin({ right: $r('app.float.spacing_small') })
        Text(this.upcomingTitle())
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(durationText(this.upcomingMinutes()))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.deviation_over'))
        Text(this.upcomingKind() === UpcomingKind.START
          ? $r('app.string.reminder_starts_in') : $r('app.string.reminder_due_in'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: $r('app.float.spacing_xsmall') })
      }
      .width('100%')
      .padding($r('app.float.spacing_medium'))
      .backgroundColor($r('app.color.card_background'))
      .borderRadius($r('app.float.radius_card'))
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: $r('app.float.spacing_medium') })
    }
  }

  /** 首页快捷入口：时间轴 / 批量 / 标签 / 设置 */
  @Builder
  QuickEntries() {
    Row() {
      Text($r('app.string.entry_timeline'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openTimeline();
        })
      Text($r('app.string.entry_batch'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openBatch();
        })
      Text($r('app.string.entry_tags'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openTags();
        })
      Text($r('app.string.entry_calibration'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .padding({ right: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openCalibration();
        })
      Text($r('app.string.entry_settings'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .onClick(() => {
          this.openSettings();
        })
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  /** 锁屏遮罩：设置过应用锁口令时盖在整个页面之上 */
  @Builder
  LockScreen() {
    Column() {
      Text($r('app.string.lock_title'))
        .fontSize($r('app.float.font_title'))
        .fontColor($r('app.color.text_primary'))
        .margin({ bottom: $r('app.float.spacing_medium') })
      Text($r('app.string.lock_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: $r('app.float.spacing_medium') })
      TextInput({ text: this.lockInput, placeholder: $r('app.string.placeholder_lock_input') })
        .type(InputType.Password)
        .maxLength(6)
        .height($r('app.float.height_input'))
        .onChange((value: string) => {
          this.lockInput = value;
        })
      Button($r('app.string.action_unlock'))
        .width('100%')
        .height($r('app.float.height_button'))
        .margin({ top: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.tryUnlock();
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding($r('app.float.spacing_xlarge'))
    .backgroundColor($r('app.color.page_background'))
  }

  /** 隐私政策正文（无参 @Builder，直接读资源） */
  @Builder
  PrivacyPolicyBody() {
    Column() {
      Text($r('app.string.privacy_policy_title'))
        .fontSize($r('app.float.font_subtitle'))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p1'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p2'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p3'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p4'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p5'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p6'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p7'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.privacy_p8'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 首次启动的隐私政策弹窗（显著提示，必须先同意才进入 App） */
  @Builder
  PrivacyConsent() {
    Column() {
      Text($r('app.string.privacy_consent_title'))
        .fontSize($r('app.float.font_title'))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_medium') })
      Scroll() {
        Column() {
          Text($r('app.string.privacy_consent_summary'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ bottom: $r('app.float.spacing_medium') })
          if (this.showPolicyText) {
            this.PrivacyPolicyBody()
          }
        }
        .width('100%')
        .padding($r('app.float.spacing_large'))
        .backgroundColor($r('app.color.card_background'))
        .borderRadius($r('app.float.radius_card'))
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)

      Text(this.showPolicyText ? $r('app.string.filter_panel_hide') : $r('app.string.action_view_privacy'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: $r('app.float.spacing_medium'), bottom: $r('app.float.spacing_small') })
        .onClick(() => {
          this.showPolicyText = !this.showPolicyText;
        })

      Button($r('app.string.privacy_agree'))
        .width('100%')
        .height($r('app.float.height_button'))
        .margin({ bottom: $r('app.float.spacing_small') })
        .onClick(() => {
          this.agreePrivacy();
        })
      Button($r('app.string.privacy_disagree'))
        .width('100%')
        .height($r('app.float.height_button'))
        .backgroundColor($r('app.color.tag_background'))
        .fontColor($r('app.color.text_secondary'))
        .onClick(() => {
          this.declinePrivacy();
        })
    }
    .width('100%')
    .height('100%')
    .padding($r('app.float.spacing_xlarge'))
    .backgroundColor($r('app.color.page_background'))
    .alignItems(HorizontalAlign.Center)
  }

  /** 首次进入的功能介绍：一眼说清 Dayer 不是普通待办，而是估时校准工具 */
  @Builder
  WelcomeOverlay() {
    Column() {
      Text($r('app.string.welcome_title'))
        .fontSize($r('app.float.font_title'))
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })
      Text($r('app.string.welcome_subtitle'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_large') })

      Column() {
        this.WelcomePoint($r('app.string.welcome_point_1'))
        this.WelcomePoint($r('app.string.welcome_point_2'))
        this.WelcomePoint($r('app.string.welcome_point_3'))
        this.WelcomePoint($r('app.string.welcome_point_4'))
      }
      .width('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.card_background'))
      .borderRadius($r('app.float.radius_card'))
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Button($r('app.string.welcome_start'))
        .width('100%')
        .height($r('app.float.height_button'))
        .margin({ top: $r('app.float.spacing_large') })
        .onClick(() => {
          this.finishWelcome();
        })
    }
    .width('100%')
    .height('100%')
    .padding($r('app.float.spacing_xlarge'))
    .backgroundColor($r('app.color.page_background'))
    .alignItems(HorizontalAlign.Start)
  }

  /** 欢迎页里的单条介绍（入参是永不变化的资源文案，不需要随状态刷新） */
  @Builder
  WelcomePoint(text: Resource) {
    Row() {
      Text('•')
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.accent'))
        .margin({ right: $r('app.float.spacing_small') })
      Text(text)
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  build() {
    Stack() {
      Navigation(this.pathStack) {
      Column() {
        if (this.isToday()) {
          this.QuickEntries()
          this.HomeCalibration()
          this.UpcomingBanner()
        }

        // 进行中的任务排在最上面：它是此刻唯一还在变化的东西。
        // 只在今天显示 —— 历史日的列表里完全可能含「那天创建、至今没做完」的任务，
        // 而「已用/还剩」是此刻的进度，把它贴到一个过去的日子上就是在编造历史。
        if (this.isToday() && this.focusTask() !== null) {
          this.RunningCard()
        }

        if (this.loaded && this.visibleTasks().length === 0) {
          this.EmptyState()
        } else if (this.homeView === HOME_VIEW_TIMELINE) {
          this.HomeTimeline()
        } else if (this.homeView === HOME_VIEW_BOARD) {
          this.HomeBoard()
        } else {
          List() {
            ForEach(this.visibleTasks(), (task: Task) => {
              ListItem() {
                TaskListItem({
                  title: task.title,
                  status: task.status,
                  estimatedMinutes: task.estimatedMinutes,
                  priority: task.priority,
                  completedLate: task.isCompletedLate(),
                  deviationKind: calcDeviation(task.estimatedMinutes, task.actualStartTime, task.actualEndTime).kind,
                  diffMinutes: calcDeviation(task.estimatedMinutes, task.actualStartTime, task.actualEndTime).diffMinutes,
                  pinned: task.pinned,
                  starred: task.starred
                })
              }
              .margin({ bottom: $r('app.float.spacing_medium') })
              .onClick(() => {
                this.openDetail(task.id);
              })
            }, (task: Task) => this.keyOf(task))
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        }

        // 今天给「新建任务」：创建时间就是此刻，任务落在今天，与这一屏是同一件事。
        // 历史日给「补记任务」：把正在浏览的那一天的零点带进编辑页，任务因此归到那一天 ——
        // 按钮做的事和它所在的这一屏仍然是同一件事。
        // （旧实现在历史日干脆不渲染按钮，理由是「点它在别处生效」；补记这个能力把那条理由消掉了。）
        //
        // ⚠️ 这两支刻意留在 build() 里、不抽成 @Builder：带上参数就会退化成按值传递，
        // 翻日期时这里会停在首帧（本项目在 TaskDetailPage.MetricColumn 上吃过一次）。
        if (this.isToday()) {
          Button($r('app.string.action_new_task'))
            .width('100%')
            .height($r('app.float.height_button'))
            .margin({ top: $r('app.float.spacing_medium') })
            .onClick(() => {
              this.openNewTask();
            })
        } else {
          Button($r('app.string.action_backfill_task'))
            .width('100%')
            .height($r('app.float.height_button'))
            .margin({ top: $r('app.float.spacing_medium') })
            .onClick(() => {
              this.openBackfillTask();
            })
        }
      }
      .width('100%')
      .height('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.page_background'))
    }
    .title(this.DaySwitcher)
    .navDestination(this.PageMap)

      if (this.privacyConsentNeeded) {
        this.PrivacyConsent()
      } else if (this.locked) {
        this.LockScreen()
      } else if (this.welcomeNeeded) {
        this.WelcomeOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }
}
