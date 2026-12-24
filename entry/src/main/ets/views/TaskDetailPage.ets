import { BusinessError } from '@kit.BasicServicesKit';
import { confirmDialog, showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { calcDeviation, DeviationKind, DeviationResult, formatDate, formatDateTime } from '../common/TimeUtil';
import {
  calcProgress,
  LIVE_TICK_MS,
  ProgressResult,
  ProgressStage
} from '../common/TaskProgress';
import {
  applyComplete,
  applyMarkUnfinished,
  applyRestartTiming,
  applySetActualDuration,
  applyStart,
  applyUndoComplete,
  nextOccurrence
} from '../common/TaskFlow';
import { pomodoroAt, PomodoroPhase, PomodoroState } from '../common/Pomodoro';
import { deviationColor, deviationLabelText, durationText, statusText, QUICK_MINUTES } from '../model/TaskConstants';
import { RepeatRule, Task, TaskStatus } from '../model/Task';
import { Tag } from '../model/Tag';
import { TagDao } from '../data/TagDao';
import { ROUTE_TASK_EDIT, TaskRouteParam } from '../model/RouteName';
import { HISTORY_LIMIT, TaskDao } from '../data/TaskDao';
import { BiasSample } from '../common/EstimateBias';
import { FinishPrediction, predictFinish } from '../common/EstimatePrediction';
import { resolveBias } from '../common/ReferenceClass';

const TAG: string = 'TaskDetailPage';

function repeatLabelText(rule: number): Resource {
  if (rule === RepeatRule.DAILY) {
    return $r('app.string.repeat_daily');
  }
  if (rule === RepeatRule.WEEKLY) {
    return $r('app.string.repeat_weekly');
  }
  if (rule === RepeatRule.MONTHLY) {
    return $r('app.string.repeat_monthly');
  }
  return $r('app.string.repeat_display_none');
}

/**
 * 任务详情页：状态流转 + 预估/实际/偏差对照。
 *
 * 展示用的字段都放在独立的 @State 基本类型里，而不是直接绑 this.task 的字段 ——
 * @State 只观测到「对象被整体替换」这一层，直接改 task.status 不会触发重绘。
 * 每次改动后调用 syncFromTask() 把 Task 的状态同步回 @State。
 *
 * 间距一律用 .margin()：Row/Column 的 space 参数类型是 string | number，收不了 $r() 资源。
 */
@Component
export struct TaskDetailPage {
  taskId: number = 0;
  pathStack: NavPathStack = new NavPathStack();
  /** 状态或数据变化后通知父页刷新列表 */
  onChanged: () => void = () => {};

  /** 真实数据。普通成员，不作为渲染依据，渲染一律读下面那组 @State */
  private task: Task = new Task();

  @State titleText: string = '';
  @State status: number = TaskStatus.NOT_STARTED;
  @State estimatedMinutes: number = 0;
  @State actualStartTime: number = 0;
  @State actualEndTime: number = 0;
  @State createTime: number = 0;
  @State completedLate: boolean = false;
  @State deviationReason: string = '';
  /** 偏差原因有未保存的改动时才显示保存按钮 */
  @State reasonDirty: boolean = false;
  /** 补记实际用时的输入框原始文本，保存时才解析 */
  @State actualMinutesText: string = '';
  @State bufferMinutes: number = 0;
  @State deadline: number = 0;
  @State planStartTime: number = 0;
  @State repeatRule: number = RepeatRule.NONE;
  @State repeatEnd: number = 0;
  @State pinned: boolean = false;
  @State starred: boolean = false;
  @State archived: boolean = false;
  /** 标签名摘要（用「、」连接）；没有标签为空串 */
  @State tagSummary: string = '';
  @State procrastinateMinutesText: string = '';
  @State procrastinateReason: string = '';
  @State pomodoroOn: boolean = false;

  /**
   * 实时钟。正在计时的任务「实际耗时」是「到现在为止」，必须由它驱动。
   *
   * ⚠️ 与首页同一个规矩：**这里是本页唯一的时间来源**，@Builder 里绝不能直接写
   * `Date.now()` —— 那样这次渲染读不到任何 @State，依赖追踪断掉，分钟数会停在首帧。
   */
  @State now: number = 0;
  /** 已完成且有计时的历史样本，用于预测进行中任务的完成时刻 */
  @State biasSamples: BiasSample[] = [];
  /** 计时器句柄，-1 表示没开（setInterval 的 id 从 0 起） */
  private tickerId: number = -1;

  /**
   * 应用是否在前台，由 EntryAbility 在 onForeground/onBackground 里写入 AppStorage。
   *
   * 切后台时停表（没人看，没必要每 30 秒醒一次）；回到前台立刻对钟并重新拉一次库 ——
   * 不能指望 onWillShow：它是导航生命周期，不保证跟着应用前后台切换触发。
   * ⚠️ 字符串 key 必须与 EntryAbility.ets 里 setOrCreate 的 key 一致。
   */
  @StorageLink('appForeground') @Watch('onAppForegroundChange') appForeground: boolean = true;
  /** 本页当前是否在栈顶可见（由 onWillShow / onWillHide 维护），防止被盖住时回前台误启计时表 */
  private visibleOnScreen: boolean = false;

  aboutToAppear(): void {
    this.now = Date.now();
    this.load();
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

  /** 按该分类历史中位倍率预测完成时刻；样本不足返回 null */
  private prediction(): FinishPrediction | null {
    if (this.estimatedMinutes <= 0 || this.actualStartTime <= 0) {
      return null;
    }
    const resolved = resolveBias(this.biasSamples, this.task.categoryId);
    return predictFinish(this.actualStartTime, this.estimatedMinutes, resolved.result);
  }

  private forecastPrefix(): Resource {
    if (resolveBias(this.biasSamples, this.task.categoryId).personal) {
      return $r('app.string.forecast_prefix_personal');
    }
    return $r('app.string.forecast_prefix_prior');
  }

  private forecastTime(): string {
    const p: FinishPrediction | null = this.prediction();
    if (p === null) {
      return '';
    }
    const full: string = formatDateTime(p.predictedEnd);
    return full.length >= 16 ? full.substring(11, 16) : full;
  }

  private forecastDelta(): Resource {
    const p: FinishPrediction | null = this.prediction();
    if (p === null || p.deltaMinutes === 0) {
      return $r('app.string.forecast_same');
    }
    if (p.deltaMinutes > 0) {
      return $r('app.string.forecast_late', p.deltaMinutes);
    }
    return $r('app.string.forecast_early', Math.abs(p.deltaMinutes));
  }

  aboutToDisappear(): void {
    this.stopLiveTick();
  }

  // NavDestination 没有 onPageShow/onPageHide，用 onWillShow/onWillHide
  // （@since 12，Callback<void>）。刻意不用 onShown/onHidden：它们的回调参数类型
  // VisibilityChangeReason 的枚举成员是 @since 21，超出本工程的 API 15。

  private onAppForegroundChange(): void {
    if (!this.appForeground) {
      this.stopLiveTick();
      return;
    }
    // 回前台：立刻用新的墙上时钟重算一次。只有本页可见时才 load（会顺带重启计时表）——
    // 若正被编辑页压在下面，onWillShow 回来时会自己 load + syncLiveTick。
    this.now = Date.now();
    if (this.visibleOnScreen) {
      this.load();
    }
  }

  private startLiveTick(): void {
    // 幂等：onWillShow 每次进来都调，重复开表会丢掉前一个句柄、再也停不掉
    if (this.tickerId !== -1) {
      return;
    }
    // 只有正在计时的任务才需要每 30 秒重算一次
    if (!this.isRunning()) {
      return;
    }
    this.tickerId = setInterval(() => {
      this.now = Date.now();
    }, LIVE_TICK_MS);
  }

  private stopLiveTick(): void {
    if (this.tickerId === -1) {
      return;
    }
    clearInterval(this.tickerId);
    // 复位成哨兵，否则下一次 startLiveTick 会因为「已经开着」直接 return，表再也起不来
    this.tickerId = -1;
  }

  /** 状态变了（点开始/完成/撤销）之后要重新判断该不该有表在走 */
  private syncLiveTick(): void {
    if (this.isRunning()) {
      this.startLiveTick();
    } else {
      this.stopLiveTick();
    }
  }

  /**
   * 从编辑页返回时也要重新拉一次：编辑页是通过 PageMap 构造的，
   * 它的 onChanged 只回调到首页，传不到本页，所以本页用「每次显示都自查」来兜底。
   */
  private load(): void {
    TaskDao.queryById(this.taskId)
      .then((task: Task | null) => {
        if (task === null) {
          Logger.warn(TAG, `task ${this.taskId} not found`);
          return;
        }
        this.task = task;
        this.syncFromTask();
        this.loadTagSummary();
        // 从库里读回的状态才是真的：可能这次进来它已经是「已完成」了
        this.syncLiveTick();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `load task ${this.taskId} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  private syncFromTask(): void {
    // 每次同步数据都重新对一次钟：从后台回来时 now 可能已经是几分钟前的值了
    this.now = Date.now();
    this.titleText = this.task.title;
    this.status = this.task.status;
    this.estimatedMinutes = this.task.estimatedMinutes;
    this.actualStartTime = this.task.actualStartTime;
    this.actualEndTime = this.task.actualEndTime;
    this.createTime = this.task.createTime;
    this.completedLate = this.task.isCompletedLate();
    this.deviationReason = this.task.deviationReason;
    this.reasonDirty = false;
    // 已有计时数据就把当前值填进补记框，用户要改就是在原值上改
    this.actualMinutesText = this.hasDeviationNumber()
      ? this.deviation().actualMinutes.toString()
      : '';
    this.bufferMinutes = this.task.bufferMinutes;
    this.deadline = this.task.deadline;
    this.planStartTime = this.task.planStartTime;
    this.repeatRule = this.task.repeatRule;
    this.repeatEnd = this.task.repeatEnd;
    this.pinned = this.task.pinned;
    this.starred = this.task.starred;
    this.archived = this.task.archived;
    this.procrastinateMinutesText = this.task.procrastinateMinutes > 0
      ? this.task.procrastinateMinutes.toString() : '';
    this.procrastinateReason = this.task.procrastinateReason;
  }

  /** 读取这个任务的标签并拼成摘要（内置标签的库内名字就是中文，直接可用） */
  private loadTagSummary(): void {
    TagDao.getTaskTagIds(this.taskId)
      .then((ids: number[]) => {
        if (ids.length === 0) {
          this.tagSummary = '';
          return;
        }
        TagDao.listTags()
          .then((tags: Tag[]) => {
            const names: string[] = [];
            for (const tag of tags) {
              if (ids.indexOf(tag.id) >= 0) {
                names.push(tag.name);
              }
            }
            this.tagSummary = names.join('、');
          })
          .catch((err: BusinessError) => {
            Logger.warn(TAG, `listTags failed: ${err.code} ${err.message}`);
          });
      })
      .catch((err: BusinessError) => {
        Logger.warn(TAG, `loadTagSummary failed: ${err.code} ${err.message}`);
      });
  }

  private deviation(): DeviationResult {
    return calcDeviation(this.estimatedMinutes, this.actualStartTime, this.actualEndTime);
  }

  /** 只有算出真实耗时的三种结论才带数字 */
  private hasDeviationNumber(): boolean {
    const kind: DeviationKind = this.deviation().kind;
    return kind === DeviationKind.ACCURATE || kind === DeviationKind.OVER || kind === DeviationKind.UNDER;
  }

  /**
   * 正在计时：点过开始、还没结束。
   *
   * 这一段此前是错的：`calcDeviation` 在 actualEndTime 为 0 时返回 NO_TIMING_DATA，
   * 于是一个已经跑了 20 分钟的任务在详情页显示「未记录计时」，与事实相反。
   */
  private isRunning(): boolean {
    return this.status === TaskStatus.IN_PROGRESS && this.actualStartTime > 0;
  }

  private liveProgress(): ProgressResult {
    return calcProgress(this.estimatedMinutes, this.actualStartTime, this.now);
  }

  /**
   * 第二栏的表头。计时中写「已用」而不是「实际耗时」—— 后者听着像最终值，
   * 而此刻它只是「到目前为止」，任务可能还要再跑一小时。
   */
  private actualColumnLabel(): Resource {
    return this.isRunning()
      ? $r('app.string.label_progress_elapsed')
      : $r('app.string.label_actual_time');
  }

  /**
   * 第二栏的数值。计时中是已用时长，结束后才是实际耗时或结论。
   * 时钟回拨时显示「—」：此时算出来的任何分钟数都不可信，不如不显示。
   */
  private actualColumnText(): Resource {
    if (this.isRunning()) {
      const progress: ProgressResult = this.liveProgress();
      if (progress.stage === ProgressStage.CLOCK_BACKWARD) {
        return $r('app.string.progress_unavailable');
      }
      return durationText(progress.elapsedMinutes);
    }
    return this.hasDeviationNumber()
      ? durationText(this.deviation().actualMinutes)
      : deviationLabelText(this.deviation().kind);
  }

  /**
   * 第三栏的表头。计时中还没有结论可说，所以这一栏说的是进度而不是「偏差」；
   * 「还剩 / 已超出」本身就把方向说清楚了，数值只放时长。
   *
   * 表头承载文案、数值只放时长，是为了不让三栏中的任何一栏折行：
   * 这里曾经把整句「已用 13 分钟」塞进第二栏，三栏各占 1/3 宽度，
   * 它比相邻两栏多出一个数字的宽度，于是「分钟」两个字被拆到第二行。
   */
  private deviationColumnLabel(): Resource {
    if (!this.isRunning()) {
      return $r('app.string.label_deviation');
    }
    return this.liveProgress().stage === ProgressStage.OVER
      ? $r('app.string.label_progress_over')
      : $r('app.string.label_progress_remaining');
  }

  /** 第三栏的数值。计时中是剩余/超出时长（方向由表头给出），结束后才是偏差数字或结论 */
  private deviationColumnText(): Resource {
    if (this.isRunning()) {
      const progress: ProgressResult = this.liveProgress();
      if (progress.stage === ProgressStage.CLOCK_BACKWARD) {
        return $r('app.string.progress_unavailable');
      }
      return progress.stage === ProgressStage.OVER
        ? durationText(Math.abs(progress.remainingMinutes))
        : durationText(progress.remainingMinutes);
    }
    return this.hasDeviationNumber()
      ? durationText(Math.abs(this.deviation().diffMinutes))
      : deviationLabelText(this.deviation().kind);
  }

  private deviationColumnColor(): Resource {
    if (this.isRunning()) {
      // 计时中不是好坏评价，超时了才转暖色；时钟异常也用暖色把它标出来
      const stage: ProgressStage = this.liveProgress().stage;
      return stage === ProgressStage.OVER || stage === ProgressStage.CLOCK_BACKWARD
        ? $r('app.color.deviation_over')
        : $r('app.color.accent');
    }
    return deviationColor(this.deviation().kind);
  }

  private isSettled(): boolean {
    return this.status === TaskStatus.COMPLETED || this.status === TaskStatus.UNFINISHED;
  }

  private persist(nextTask: Task | null = null): void {
    const sourceId: number = this.task.id;
    TaskDao.update(this.task)
      .then(() => {
        this.syncFromTask();
        // 完成之后表就该停了，别让一个已经结束的任务继续每 30 秒重算一次
        this.syncLiveTick();
        this.onChanged();
        if (nextTask !== null) {
          this.createNextOccurrence(nextTask, sourceId);
        }
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `update task ${this.taskId} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
      });
  }

  /** 重复任务完成后自动生成下一次实例，并复制标签绑定 */
  private createNextOccurrence(nextTask: Task, sourceId: number): void {
    TaskDao.insert(nextTask)
      .then((rowId: number) => {
        TagDao.copyTaskTags(sourceId, rowId).catch((err: BusinessError) => {
          Logger.warn(TAG, `copy tags to next occurrence failed: ${err.code} ${err.message}`);
        });
        this.onChanged();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `insert next occurrence failed: ${err.code} ${err.message}`);
      });
  }

  private resolveString(res: Resource): string {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return '';
      }
      return ctx.resourceManager.getStringSync(res.id);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.warn(TAG, `resolveString failed: ${e.code} ${e.message}`);
      return '';
    }
  }

  // 状态流转的守卫都在 TaskFlow 里：函数返回 false 表示这次点击是无效的重复操作，
  // 不落库、不刷新，避免「点两下把开始时间推后」这类静默错误。
  private onStart(): void {
    if (applyStart(this.task, Date.now())) {
      this.persist();
    }
  }

  private onComplete(): void {
    const now: number = Date.now();
    if (applyComplete(this.task, now)) {
      // 重复任务：完成这一次就生成下一次；不重复的任务 here 返回 null
      this.persist(nextOccurrence(this.task, now));
    }
  }

  private onUndoComplete(): void {
    if (applyUndoComplete(this.task)) {
      this.persist();
    }
  }

  private onMarkUnfinished(): void {
    if (applyMarkUnfinished(this.task, Date.now())) {
      this.persist();
    }
  }

  /**
   * 时钟异常后的恢复动作：以现在为新起点重新计时。
   * 守卫在 TaskFlow.applyRestartTiming 里 —— 只在起点落在未来时才会真的改动。
   */
  private onRestartTiming(): void {
    if (applyRestartTiming(this.task, Date.now())) {
      this.persist();
    }
  }

  private togglePinned(): void {
    this.task.pinned = !this.task.pinned;
    this.persist();
  }

  private toggleStarred(): void {
    this.task.starred = !this.task.starred;
    this.persist();
  }

  private toggleArchived(): void {
    this.task.archived = !this.task.archived;
    const nowArchived: boolean = this.task.archived;
    this.persist();
    showToast(this.getUIContext(), nowArchived
      ? $r('app.string.toast_archived') : $r('app.string.toast_unarchived'));
  }

  private onDuplicate(): void {
    const src: Task = this.task;
    const suffix: string = this.resolveString($r('app.string.copy_suffix'));
    const maxBase: number = 50 - suffix.length;
    const baseTitle: string = src.title.length > maxBase ? src.title.substring(0, maxBase) : src.title;
    const copy: Task = new Task();
    copy.title = baseTitle + suffix;
    copy.detail = src.detail;
    copy.estimatedMinutes = src.estimatedMinutes;
    copy.priority = src.priority;
    copy.categoryId = src.categoryId;
    copy.createTime = Date.now();
    copy.planStartTime = src.planStartTime;
    copy.deadline = src.deadline;
    copy.bufferMinutes = src.bufferMinutes;
    copy.repeatRule = src.repeatRule;
    copy.repeatEnd = src.repeatEnd;
    // 状态、计时、拖延记录都是某一次执行的事实，副本从「待开始」重新开始
    TaskDao.insert(copy)
      .then((rowId: number) => {
        TagDao.copyTaskTags(src.id, rowId).catch((err: BusinessError) => {
          Logger.warn(TAG, `copy tags failed: ${err.code} ${err.message}`);
        });
        showToast(this.getUIContext(), $r('app.string.toast_task_copied'));
        this.onChanged();
        this.pathStack.pop();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `duplicate task failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
      });
  }

  private onSaveProcrastination(): void {
    let minutes: number = 0;
    if (this.procrastinateMinutesText.length > 0) {
      const parsed: number = Number.parseInt(this.procrastinateMinutesText, 10);
      minutes = Number.isNaN(parsed) || parsed < 0 ? 0 : Math.min(parsed, 1440);
    }
    this.task.procrastinateMinutes = minutes;
    this.task.procrastinateReason = this.procrastinateReason;
    this.persist();
    showToast(this.getUIContext(), $r('app.string.toast_procrastinate_saved'));
  }

  /** 番茄钟状态：由「现在 - 开始时间」派生，不单独维护计时器状态 */
  private pomodoroState(): PomodoroState {
    const elapsed: number = this.now > this.actualStartTime ? this.now - this.actualStartTime : 0;
    return pomodoroAt(elapsed);
  }

  private onSaveReason(): void {
    this.task.deviationReason = this.deviationReason;
    this.persist();
  }

  /** 与编辑页 parseMinutes 同一套规则：非法输入一律归 0，由校验统一拦下 */
  private parseActualMinutes(): number {
    if (this.actualMinutesText.length === 0) {
      return 0;
    }
    const parsed: number = Number.parseInt(this.actualMinutesText, 10);
    return Number.isNaN(parsed) ? 0 : parsed;
  }

  /**
   * 补记实际用时。
   * 用户忘了点「开始」时，这是他唯一能贡献样本的入口 —— 没有样本，
   * 「你这类任务通常是预估的几倍」就永远算不出来。
   */
  private onSaveActualMinutes(): void {
    const minutes: number = this.parseActualMinutes();
    if (minutes <= 0) {
      showToast(this.getUIContext(), $r('app.string.error_actual_invalid'));
      return;
    }
    if (applySetActualDuration(this.task, minutes)) {
      this.persist();
    }
  }

  private onEdit(): void {
    this.pathStack.pushPathByName(ROUTE_TASK_EDIT, new TaskRouteParam(this.taskId));
  }

  private onDelete(): void {
    confirmDialog(this.getUIContext(),
      $r('app.string.dialog_delete_title'),
      $r('app.string.dialog_delete_message'),
      $r('app.string.dialog_confirm'),
      $r('app.string.dialog_cancel'),
      () => {
        this.doDelete();
      });
  }

  private doDelete(): void {
    TaskDao.remove(this.taskId)
      .then(() => {
        this.onChanged();
        this.pathStack.pop();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `delete task ${this.taskId} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_delete_failed'));
      });
  }

  /**
   * 核心对照区：预计 / 实际 / 偏差。
   *
   * ⚠️ 刻意写成**无参数**的 @Builder，所有值都在内部直接读 this.*。
   * 带参数的 @Builder 默认按值传递，状态变量变化**不会**引起其内部重绘 ——
   * 官方《@Builder装饰器：自定义构建函数》原文：「当传递的参数为状态变量时，
   * 状态变量的改变不会引起@Builder方法内的UI刷新」，只有「单参数 + 对象字面量」
   * 的按引用传递才刷新。此前写成 MetricColumn(label, value, color) 三个参数，
   * 整块卡片便永久停在首帧：同一份 deviation() 在两处给出互相排斥的结论 ——
   * 卡片第三栏显示「未记录计时」，紧邻其下直接渲染的那行却显示「节省」。
   * 官方对这类场景的建议就是「通过 this 访问组件的状态变量，而不是通过参数传递」。
   *
   * 本卡片有两种形态：任务结束后是「预计 / 实际 / 偏差」三个结论；**正在计时**时是
   * 「预计 / 已用 / 当前进度」+ 进度条。后者此前显示的是「未记录计时」——
   * calcDeviation 在 actualEndTime 为 0 时确实无话可说，但那个位置恰恰是事实的反面：
   * 一个已经跑了 20 分钟的任务被写成「没计时」。
   */
  @Builder
  MetricRow() {
    Column() {
      Row() {
        Column() {
          Text($r('app.string.label_estimated_time'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .margin({ bottom: $r('app.float.spacing_xsmall') })
          // 三栏都只占 1/3 宽，值却是「未记录计时」这样的 5 个字，18fp 下放不进一行。
          // 用自适应字号而不是 maxLines(2)：折行会让这一格变成两行高，三栏的表头就不在同一条
          // 基线上（实测中间那栏折行后，左右两个表头看起来一个偏上一个偏下）。
          // 官方 @since 7 的 minFontSize / maxFontSize：与 maxLines 搭配使用时按需缩小，
          // 默认策略 TextHeightAdaptivePolicy.MAX_LINES_FIRST 正是「装不下就缩」。
          // ⚠️ 自适应生效时 fontSize 会被忽略，所以这里刻意不写 .fontSize()，
          // 而是把 font_subtitle 作为 maxFontSize 传入 —— 短值时大小与其它栏完全一致。
          Text(durationText(this.estimatedMinutes))
            .maxLines(1)
            .minFontSize($r('app.float.font_small'))
            .maxFontSize($r('app.float.font_subtitle'))
            .fontColor($r('app.color.text_primary'))
            .textAlign(TextAlign.Center)
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1)
        .margin({ right: $r('app.float.spacing_medium') })

        Column() {
          Text(this.actualColumnLabel())
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .margin({ bottom: $r('app.float.spacing_xsmall') })
          Text(this.actualColumnText())
            .maxLines(1)
            .minFontSize($r('app.float.font_small'))
            .maxFontSize($r('app.float.font_subtitle'))
            .fontColor($r('app.color.text_primary'))
            .textAlign(TextAlign.Center)
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1)
        .margin({ right: $r('app.float.spacing_medium') })

        Column() {
          // 计时中这一栏说的不是「偏差」（还没有结论），而是「还剩 / 已超出」，
          // 表头必须跟着换 —— 否则「预估偏差：还剩 3 分钟」是两件事混在一起
          Text(this.deviationColumnLabel())
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .margin({ bottom: $r('app.float.spacing_xsmall') })
          Text(this.deviationColumnText())
            .maxLines(1)
            .minFontSize($r('app.float.font_small'))
            .maxFontSize($r('app.float.font_subtitle'))
            .fontColor(this.deviationColumnColor())
            .textAlign(TextAlign.Center)
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1)
      }
      .width('100%')

      // 计时中把「已用 / 预计」画成条。三栏数字要一个个读，条形是一眼就能看出还剩多少，
      // 而这一屏最该被一眼看到的恰恰就是「还剩多少」。时钟异常时不画条（数字是「—」），
      // 换成原因说明 + 恢复按钮。
      if (this.isRunning()) {
        if (this.liveProgress().stage === ProgressStage.CLOCK_BACKWARD) {
          this.ClockAnomalyNotice()
        } else {
          Progress({ value: this.liveProgress().percent, total: 100, type: ProgressType.Linear })
            .color(this.deviationColumnColor())
            .backgroundColor($r('app.color.tag_background'))
            .width('100%')
            .margin({ top: $r('app.float.spacing_large') })

          // 按你历史节奏预测的完成时刻（样本不足时不显示）
          if (this.prediction() !== null) {
            Column() {
              Row() {
                Text(this.forecastPrefix())
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.text_secondary'))
                Text(this.forecastTime())
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.accent'))
                  .margin({ left: $r('app.float.spacing_xsmall'), right: $r('app.float.spacing_xsmall') })
                Text($r('app.string.progress_forecast_suffix'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              Text(this.forecastDelta())
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .margin({ top: $r('app.float.spacing_small') })
          }
        }
      }
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .margin({ bottom: $r('app.float.spacing_large') })
  }

  /**
   * 计时起点晚于当前时间（设备时钟被回拨）时的说明与恢复动作。
   * 无参数 @Builder；只在 MetricRow 里、阶段为 CLOCK_BACKWARD 时渲染。
   */
  @Builder
  ClockAnomalyNotice() {
    Column() {
      Text($r('app.string.progress_clock_backward_hint'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.deviation_over'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_medium') })

      Button($r('app.string.action_restart_timing'))
        .width('100%')
        .height($r('app.float.height_button'))
        .onClick(() => {
          this.onRestartTiming();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: $r('app.float.spacing_large') })
  }

  /**
   * 补记实际用时。
   *
   * 同样是无参数的 @Builder（理由见 MetricRow 上方那段注释）。
   * 只在任务已结束（完成/未完成）时渲染 —— 还在进行中的任务，实际用时是「到现在为止」，
   * 那个数由实际的开始/结束时间戳算，不该让用户手填一个会立刻过期的值。
   */
  @Builder
  ActualDurationCard() {
    Column() {
      Text($r('app.string.label_actual_input'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })

      TextInput({ text: this.actualMinutesText, placeholder: $r('app.string.placeholder_actual_input') })
        .type(InputType.Number)
        .maxLength(4)
        .height($r('app.float.height_input'))
        .onChange((value: string) => {
          this.actualMinutesText = value;
        })

      // Flex + Wrap：六个选项一行放不下，Row 会把最后两个挤出屏幕
      // （实测「1小时30分钟」贴到右边缘、「2小时」完全不可见）
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(QUICK_MINUTES, (item: number) => {
          Text(durationText(item))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_secondary'))
            // tag_background 而不是 card_background：本卡片自身就是 card_background（#FFFFFF），
            // 同色相叠等于没有底色，按钮会退化成一行散字，看不出可点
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
              this.actualMinutesText = item.toString();
            })
        }, (item: number) => `actual-quick-${item}`)
      }
      .width('100%')
      .margin({ top: $r('app.float.spacing_small') })

      // 已经有计时数据时这句话就不成立了，只在「未记录计时」时提示
      if (this.actualStartTime <= 0) {
        Text($r('app.string.hint_actual_input'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: $r('app.float.spacing_small') })
      }

      Button($r('app.string.action_apply_actual'))
        .width('100%')
        .height($r('app.float.height_button'))
        .margin({ top: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.onSaveActualMinutes();
        })
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: $r('app.float.spacing_large') })
  }

  /** 缓冲 / 预计开始 / 重复 / 标签 附加信息卡；全空时整块不渲染 */
  @Builder
  ExtraInfoCard() {
    if (this.bufferMinutes > 0 || this.planStartTime > 0 || this.deadline > 0
      || this.repeatRule !== RepeatRule.NONE || this.tagSummary.length > 0) {
      Column() {
        if (this.deadline > 0) {
          Row() {
            Text($r('app.string.label_deadline'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .margin({ right: $r('app.float.spacing_small') })
            Text(formatDateTime(this.deadline))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
            if (!this.isSettled()) {
              if (this.deadline > this.now) {
                Text($r('app.string.label_deadline_countdown'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.accent'))
                  .margin({ left: $r('app.float.spacing_medium') })
                Text(durationText(Math.ceil((this.deadline - this.now) / 60000)))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.accent'))
                  .margin({ left: $r('app.float.spacing_xsmall') })
              } else {
                Text($r('app.string.label_progress_over'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.deviation_over'))
                  .margin({ left: $r('app.float.spacing_medium') })
                Text(durationText(Math.ceil((this.now - this.deadline) / 60000)))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.deviation_over'))
                  .margin({ left: $r('app.float.spacing_xsmall') })
              }
            }
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })
        }
        if (this.bufferMinutes > 0) {
          Row() {
            Text($r('app.string.label_buffer_value'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .margin({ right: $r('app.float.spacing_small') })
            Text(durationText(this.bufferMinutes))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })
        }
        if (this.planStartTime > 0) {
          Row() {
            Text($r('app.string.label_plan_start_value'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .margin({ right: $r('app.float.spacing_small') })
            Text(formatDateTime(this.planStartTime))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })
        }
        if (this.repeatRule !== RepeatRule.NONE) {
          Row() {
            Text($r('app.string.label_repeat'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .margin({ right: $r('app.float.spacing_small') })
            Text(repeatLabelText(this.repeatRule))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
            if (this.repeatEnd > 0) {
              Text(formatDate(this.repeatEnd))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_secondary'))
                .margin({ left: $r('app.float.spacing_small') })
            }
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })
        }
        if (this.tagSummary.length > 0) {
          Row() {
            Text($r('app.string.label_tags_value'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .margin({ right: $r('app.float.spacing_small') })
            Text(this.tagSummary)
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.card_background'))
      .borderRadius($r('app.float.radius_card'))
      .alignItems(HorizontalAlign.Start)
      .margin({ bottom: $r('app.float.spacing_large') })
    }
  }

  /** 番茄钟卡：只在任务进行中时显示；开关只影响本页显示 */
  @Builder
  PomodoroCard() {
    Column() {
      Row() {
        Text($r('app.string.label_pomodoro'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Text(this.pomodoroOn ? $r('app.string.common_off') : $r('app.string.common_on'))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.pomodoroOn ? $r('app.color.accent') : $r('app.color.text_secondary'))
          .onClick(() => {
            this.pomodoroOn = !this.pomodoroOn;
          })
      }
      .width('100%')

      Text($r('app.string.pomodoro_hint'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: $r('app.float.spacing_small') })

      if (this.pomodoroOn) {
        Text(this.pomodoroState().phase === PomodoroPhase.FOCUS
          ? $r('app.string.pomodoro_focus', this.pomodoroState().cycle)
          : $r('app.string.pomodoro_break', this.pomodoroState().cycle))
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.accent'))
          .width('100%')
          .margin({ top: $r('app.float.spacing_small') })
        Text($r('app.string.pomodoro_remaining', this.pomodoroState().remainingMinutes))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: $r('app.float.spacing_xsmall') })
      }
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: $r('app.float.spacing_large') })
  }

  /** 拖延记录卡：手动记录拖延时长与原因（不参与计时差值计算） */
  @Builder
  ProcrastinationCard() {
    Column() {
      Text($r('app.string.label_procrastinate'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: $r('app.float.spacing_small') })

      TextInput({ text: this.procrastinateMinutesText, placeholder: $r('app.string.label_procrastinate_minutes') })
        .type(InputType.Number)
        .maxLength(4)
        .height($r('app.float.height_input'))
        .onChange((value: string) => {
          this.procrastinateMinutesText = value;
        })

      TextArea({ text: this.procrastinateReason, placeholder: $r('app.string.placeholder_procrastinate_reason') })
        .height($r('app.float.height_textarea'))
        .margin({ top: $r('app.float.spacing_small') })
        .onChange((value: string) => {
          this.procrastinateReason = value;
        })

      Button($r('app.string.action_save_procrastinate'))
        .width('100%')
        .height($r('app.float.height_button'))
        .margin({ top: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.onSaveProcrastination();
        })
    }
    .width('100%')
    .padding($r('app.float.spacing_large'))
    .backgroundColor($r('app.color.card_background'))
    .borderRadius($r('app.float.radius_card'))
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: $r('app.float.spacing_large') })
  }

  /** 置顶 / 星标 / 归档 / 复制 四个辅助动作 */
  @Builder
  MoreActions() {
    Column() {
      Row() {
        Button(this.pinned ? $r('app.string.action_unpin') : $r('app.string.action_pin'))
          .layoutWeight(1)
          .height($r('app.float.height_button'))
          .backgroundColor($r('app.color.tag_background'))
          .fontColor($r('app.color.text_primary'))
          .fontSize($r('app.float.font_caption'))
          .margin({ right: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.togglePinned();
          })
        Button(this.starred ? $r('app.string.action_unstar') : $r('app.string.action_star'))
          .layoutWeight(1)
          .height($r('app.float.height_button'))
          .backgroundColor($r('app.color.tag_background'))
          .fontColor($r('app.color.text_primary'))
          .fontSize($r('app.float.font_caption'))
          .onClick(() => {
            this.toggleStarred();
          })
      }
      .width('100%')
      .margin({ bottom: $r('app.float.spacing_small') })

      Row() {
        Button(this.archived ? $r('app.string.action_unarchive') : $r('app.string.action_archive'))
          .layoutWeight(1)
          .height($r('app.float.height_button'))
          .backgroundColor($r('app.color.tag_background'))
          .fontColor($r('app.color.text_primary'))
          .fontSize($r('app.float.font_caption'))
          .margin({ right: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.toggleArchived();
          })
        Button($r('app.string.action_duplicate'))
          .layoutWeight(1)
          .height($r('app.float.height_button'))
          .backgroundColor($r('app.color.tag_background'))
          .fontColor($r('app.color.text_primary'))
          .fontSize($r('app.float.font_caption'))
          .onClick(() => {
            this.onDuplicate();
          })
      }
      .width('100%')
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {

          Column() {
            Text(this.titleText)
              .fontSize($r('app.float.font_title'))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })

            Row() {
              Text(statusText(this.status))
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
                .margin({ right: $r('app.float.spacing_small') })

              if (this.pinned) {
                Text($r('app.string.badge_pinned'))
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
              }

              if (this.starred) {
                Text($r('app.string.badge_starred'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.priority_medium'))
                  .backgroundColor($r('app.color.tag_background'))
                  .borderRadius($r('app.float.radius_tag'))
                  .padding({
                    left: $r('app.float.spacing_small'),
                    right: $r('app.float.spacing_small'),
                    top: $r('app.float.spacing_xsmall'),
                    bottom: $r('app.float.spacing_xsmall')
                  })
                  .margin({ right: $r('app.float.spacing_small') })
              }

              if (this.archived) {
                Text($r('app.string.badge_archived'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.text_tertiary'))
                  .backgroundColor($r('app.color.tag_background'))
                  .borderRadius($r('app.float.radius_tag'))
                  .padding({
                    left: $r('app.float.spacing_small'),
                    right: $r('app.float.spacing_small'),
                    top: $r('app.float.spacing_xsmall'),
                    bottom: $r('app.float.spacing_xsmall')
                  })
                  .margin({ right: $r('app.float.spacing_small') })
              }

              if (this.completedLate) {
                Text($r('app.string.badge_completed_late'))
                  .fontSize($r('app.float.font_small'))
                  .fontColor($r('app.color.deviation_over'))
                  .backgroundColor($r('app.color.tag_background'))
                  .borderRadius($r('app.float.radius_tag'))
                  .padding({
                    left: $r('app.float.spacing_small'),
                    right: $r('app.float.spacing_small'),
                    top: $r('app.float.spacing_xsmall'),
                    bottom: $r('app.float.spacing_xsmall')
                  })
              }
            }
            .width('100%')
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          // 缓冲 / 预计开始 / 重复 / 标签等附加信息
          this.ExtraInfoCard()

          // 核心对照区：预计 / 实际 / 偏差
          this.MetricRow()

          if (this.isRunning()) {
            this.PomodoroCard()
          }

          if (this.isSettled()) {
            Text(deviationLabelText(this.deviation().kind))
              .fontSize($r('app.float.font_caption'))
              .fontColor(deviationColor(this.deviation().kind))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_large') })

            // 补记卡紧跟在对照区下方：填完立刻能看到三栏数字随之变化，
            // 因果关系放在同一屏里才看得出
            this.ActualDurationCard()
          }

          // 偏差原因：事后复盘时最有价值的一栏
          Column() {
            Row() {
              Text($r('app.string.label_deviation_reason'))
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_secondary'))
                .layoutWeight(1)
                .textAlign(TextAlign.Start)

              if (this.reasonDirty) {
                Text($r('app.string.action_save'))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.accent'))
                  .onClick(() => {
                    this.onSaveReason();
                  })
              }
            }
            .width('100%')
            .margin({ bottom: $r('app.float.spacing_small') })

            TextArea({ text: this.deviationReason, placeholder: $r('app.string.placeholder_deviation_reason') })
              .height($r('app.float.height_textarea'))
              .onChange((value: string) => {
                this.deviationReason = value;
                this.reasonDirty = true;
              })
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .margin({ bottom: $r('app.float.spacing_large') })

          this.ProcrastinationCard()

          Text(formatDate(this.createTime))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ bottom: $r('app.float.spacing_large') })

          // 状态流转按钮：按当前状态只给出合法动作，非法动作根本不渲染
          Row() {
            if (this.status === TaskStatus.NOT_STARTED) {
              Button($r('app.string.action_start'))
                .layoutWeight(1)
                .height($r('app.float.height_button'))
                .margin({ right: $r('app.float.spacing_medium') })
                .onClick(() => {
                  this.onStart();
                })
            }
            if (this.status === TaskStatus.NOT_STARTED || this.status === TaskStatus.IN_PROGRESS) {
              Button($r('app.string.action_complete'))
                .layoutWeight(1)
                .height($r('app.float.height_button'))
                .margin({ right: $r('app.float.spacing_medium') })
                .onClick(() => {
                  this.onComplete();
                })
              Button($r('app.string.action_mark_unfinished'))
                .layoutWeight(1)
                .height($r('app.float.height_button'))
                .backgroundColor($r('app.color.tag_background'))
                .fontColor($r('app.color.text_primary'))
                .onClick(() => {
                  this.onMarkUnfinished();
                })
            }
            if (this.status === TaskStatus.COMPLETED) {
              Button($r('app.string.action_undo_complete'))
                .layoutWeight(1)
                .height($r('app.float.height_button'))
                .onClick(() => {
                  this.onUndoComplete();
                })
            }
          }
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_medium') })

          // 置顶 / 星标 / 归档 / 复制
          this.MoreActions()

          Row() {
            Button($r('app.string.action_edit'))
              .layoutWeight(1)
              .height($r('app.float.height_button'))
              .backgroundColor($r('app.color.tag_background'))
              .fontColor($r('app.color.text_primary'))
              .margin({ right: $r('app.float.spacing_medium') })
              .onClick(() => {
                this.onEdit();
              })

            Button($r('app.string.action_delete'))
              .layoutWeight(1)
              .height($r('app.float.height_button'))
              .backgroundColor($r('app.color.tag_background'))
              .fontColor($r('app.color.deviation_over'))
              .onClick(() => {
                this.onDelete();
              })
          }
          .width('100%')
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
    .title($r('app.string.detail_title'))
    .onWillShow(() => {
      // onWillShow 是 Callback<void>（@since 12）。刻意不用 onShown：
      // 它的回调参数类型 VisibilityChangeReason 的枚举成员是 @since 21，超出本工程的 API 15。
      this.visibleOnScreen = true;
      this.now = Date.now();
      this.load();
    })
    .onWillHide(() => {
      // 看不见了就停表：一个每 30 秒醒一次、又没人看的定时器只是白耗电。
      // 下一次 onWillShow 会经 load() → syncLiveTick() 重新判断该不该开。
      this.visibleOnScreen = false;
      this.stopLiveTick();
    })
  }
}
