import { BusinessError } from '@kit.BasicServicesKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { calcDeviation, DayRange, formatDate, startOfDay } from '../common/TimeUtil';
import {
  activeFilterCount,
  FILTER_ANY,
  filterTasks,
  isFilterActive,
  searchWindow,
  SEARCH_7D,
  SEARCH_ALL,
  SEARCH_CUSTOM,
  SEARCH_TODAY,
  SEARCH_TOMORROW,
  TaskFilter
} from '../common/TaskFilter';
import { categoryText, priorityText, statusText } from '../model/TaskConstants';
import { Task, TaskCategory, TaskPriority, TaskStatus } from '../model/Task';
import { ROUTE_TASK_DETAIL, TaskRouteParam } from '../model/RouteName';
import { TaskDao } from '../data/TaskDao';
import { TaskListItem } from './TaskListItem';

const TAG: string = 'SearchPage';

/** 与编辑页的标题上限保持一致：搜索框不该允许比任务标题本身还长的输入 */
const MAX_KEYWORD_LENGTH: number = 50;

const RANGE_OPTIONS: number[] = [SEARCH_ALL, SEARCH_TODAY, SEARCH_TOMORROW, SEARCH_7D, SEARCH_CUSTOM];
const STATUS_OPTIONS: number[] = [
  FILTER_ANY, TaskStatus.NOT_STARTED, TaskStatus.IN_PROGRESS,
  TaskStatus.COMPLETED, TaskStatus.UNFINISHED
];
const PRIORITY_OPTIONS: number[] = [FILTER_ANY, TaskPriority.LOW, TaskPriority.MEDIUM, TaskPriority.HIGH];
const CATEGORY_OPTIONS: number[] = [
  FILTER_ANY, TaskCategory.WORK, TaskCategory.STUDY,
  TaskCategory.LIFE, TaskCategory.ENTERTAINMENT, TaskCategory.FITNESS
];

/**
 * 以下是「枚举值 → 文案」的映射，写成 if/else 而不是查表：
 * $r('app.string.xxx') 的 key 必须是字符串字面量，不能拼接
 * （理由与 TaskConstants 里那几个映射函数、StatsPage.windowText 相同）。
 *
 * ⚠️ **绝不能把 FILTER_ANY 直接喂给 statusText / priorityText / categoryText** ——
 * categoryText 的兜底分支返回「工作」，那排 chip 会出现两个「工作」。
 * stats-review-advice 那一片在 adviceChipText 上踩过同源的坑。
 */
function rangeChipText(range: number): Resource {
  if (range === SEARCH_TODAY) {
    return $r('app.string.filter_range_today');
  }
  if (range === SEARCH_TOMORROW) {
    return $r('app.string.filter_range_tomorrow');
  }
  if (range === SEARCH_7D) {
    return $r('app.string.filter_range_7d');
  }
  if (range === SEARCH_CUSTOM) {
    return $r('app.string.filter_range_custom');
  }
  return $r('app.string.filter_any');
}

function statusChipText(value: number): Resource {
  if (value === FILTER_ANY) {
    return $r('app.string.filter_any');
  }
  return statusText(value);
}

function priorityChipText(value: number): Resource {
  if (value === FILTER_ANY) {
    return $r('app.string.filter_any');
  }
  return priorityText(value);
}

function categoryChipText(value: number): Resource {
  if (value === FILTER_ANY) {
    return $r('app.string.filter_any');
  }
  return categoryText(value);
}

/**
 * 任务搜索与筛选（需求文档 三.3）：关键词搜标题/备注 + 按时间、状态、优先级、分类筛。
 *
 * 需求原文是「快速检索**历史/当日**任务」—— 首页的列表被 selectedDayStart 钉死在某一天上，
 * 翻日期只能一天一天翻，所以这一页必须是独立的 NavDestination。
 *
 * ------------------------------------------------------------------ 三条必须守住的边界
 *
 * 1. **时间窗是「成员资格」，交给 SQL；关键词/状态/优先级/分类是「行的属性」，放内存。**
 *    换时间 chip 一律重新查库（见 reload），绝不拿上一份结果过滤 —— 与
 *    StatsPage.selectWindow 那条「换窗口必须重新查库」是同一件事，只是这里的
 *    「换窗口」发生在时间 chip 上而不是页签上。属性筛选不改变成员资格，
 *    所以放在内存里，代价是它必须是纯函数（common/TaskFilter.ets，本地单测覆盖）。
 *
 * 2. **「今日」必须走 queryByDay(..., true)，不能走 queryByRange。**
 *    首页今天的列表用的是 QUERY_TODAY_SQL，它比 QUERY_IN_RANGE_SQL 多一个
 *    `OR status IN (0,1)` 分支，让「几天前创建、至今没做完」的任务留在今天的列表里。
 *    搜索页若用 queryByRange，就会出现**搜索最糟糕的失败模式**：
 *    用户在首页看得见一条任务，进搜索页选「今日」+ 打它的标题，搜不到。
 *    queryByDay 的第三个参数文档写着「只对『今天』传 true」，它就是为这一刻设计的。
 *
 * 3. **筛选面板默认折叠**（panelOpen），开关在搜索框右边。
 *    这不是审美选择，是被实测逼出来的：输入法顶起来后应用窗口只到 y≈1660px，
 *    而「输入框 + 四排 chip」的固定高度合计约 1724px —— 面板展开着打字，
 *    结果区整个在屏幕外，用户**一个结果都看不见**。折叠后固定高度降到约 280px。
 *    代价是「设过哪些条件」得靠开关上的角标记着（见 panelToggleText）。
 *
 * ⚠️ 所有 @Builder 都是**无参数**的，需要什么就在函数体里读 this.*。
 * 带参数的 @Builder 会退化成按值传递、状态变化不引起内部重绘 ——
 * 本项目在 TaskDetailPage.MetricColumn 上吃过一次亏：整块卡片永久停在首帧，
 * **编译器不报错、单测也测不出**，只能靠肉眼发现。chip 的选中态是这里最容易踩的地方。
 *
 * ⚠️ 间距一律用 .margin()/.padding()：Row/Column 的 space 参数类型是 string|number，收不了 $r()。
 */
@Component
export struct SearchPage {
  /** 结果行要能点进详情页，所以这一页必须拿到路由栈（统计页不压栈，所以它没有） */
  pathStack: NavPathStack = new NavPathStack();

  /**
   * 本页的时间来源（算查询区间用）。**刻意不是 @State** —— 渲染路径一个字都不读它，
   * 标成 @State 反而会误导下一个人以为改它能刷新界面（同 StatsPage.now）。
   */
  private now: number = 0;
  /** 竞态令牌：连点几个时间 chip 会并发多次查询，后返回的未必是最新的 */
  private loadToken: number = 0;

  /**
   * 筛选条件。**刻意是四个标量 @State，而不是一个 @State filter: TaskFilter 对象** ——
   * @State 只观测到对象**被换掉**这一层，改字段不触发重绘，chip 的选中态会卡住不动
   * （StatsPage.stats 那条注释记着同一件事）。需要 TaskFilter 时用 currentFilter() 现拼。
   */
  @State range: number = SEARCH_ALL;
  @State keyword: string = '';
  @State status: number = FILTER_ANY;
  @State priority: number = FILTER_ANY;
  @State categoryId: number = FILTER_ANY;
  /** 只看星标 */
  @State starredOnly: boolean = false;
  /** 自定义日期那天零点（SEARCH_CUSTOM 用） */
  @State customDayStart: number = 0;

  /**
   * 筛选面板（四排 chip + 清除条件）是否展开。**默认折叠** —— 见类头注释第 3 条：
   * 折叠态才是「边打字边看结果」成立的前提。
   */
  @State panelOpen: boolean = false;

  /** 当前时间窗内、SQL 查回来的那一批（**没筛过**）。空态文案的分叉要用到它 */
  @State rawTasks: Task[] = [];
  /** rawTasks 再过一遍属性筛选的结果。渲染只读它 */
  @State results: Task[] = [];
  /** 首次查询完成前什么都不渲染，否则会先闪一下空态 */
  @State loaded: boolean = false;

  aboutToAppear(): void {
    this.now = Date.now();
    this.reload();
  }

  private currentFilter(): TaskFilter {
    return new TaskFilter(this.keyword, this.status, this.priority, this.categoryId, this.starredOnly);
  }

  /** 自定义日期选中后显示在 chip 上：把日期直接拼进 label 不方便，这里用独立文案函数 */
  private rangeLabel(range: number): string {
    return '';
  }

  private pickCustomDate(): void {
    const now: number = this.now > 0 ? this.now : Date.now();
    const selected: Date = this.customDayStart > 0 ? new Date(this.customDayStart) : new Date(now);
    try {
      this.getUIContext().showDatePickerDialog({
        start: new Date(2000, 0, 1),
        end: new Date(2100, 11, 31),
        selected: selected,
        onDateAccept: (value: Date) => {
          this.customDayStart = startOfDay(value.getTime());
          this.range = SEARCH_CUSTOM;
          this.now = Date.now();
          this.reload();
        }
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `showDatePickerDialog failed: ${e.code} ${e.message}`);
    }
  }

  private hasFilters(): boolean {
    return isFilterActive(this.currentFilter());
  }

  /** 已设条件的维数（**含时间范围**，与 hasFilters 口径不同，见 activeFilterCount 的注释） */
  private filterCount(): number {
    return activeFilterCount(this.currentFilter(), this.range);
  }

  /**
   * 开关的文案，三态：
   *   面板开着 → 「收起」（四排 chip 就在眼前，角标是多余的）；
   *   面板关着且设过条件 → 「筛选 N」—— **这是折叠态下用户唯一能看出「还有条件没清」的地方**，
   *     少了它会掉进最坏的坑：结果被条件滤得只剩几条，而界面上没有任何东西说明为什么；
   *   否则 → 「筛选」。
   */
  private panelToggleText(): Resource {
    if (this.panelOpen) {
      return $r('app.string.filter_panel_hide');
    }
    const count: number = this.filterCount();
    return count > 0 ? $r('app.string.filter_panel_count', count) : $r('app.string.filter_panel');
  }

  /** 面板开着、或还有条件没清 → 用选中色，提醒「这里还有东西」。配色与 chip 的选中态同一套 */
  private panelToggleAccent(): boolean {
    return this.panelOpen || this.filterCount() > 0;
  }

  private togglePanel(): void {
    this.panelOpen = !this.panelOpen;
  }

  /**
   * 查库。**只有时间窗变化才调它** —— 关键词与三个属性 chip 都走 applyFilter()。
   */
  private reload(): void {
    const token: number = ++this.loadToken;
    const range: DayRange = searchWindow(this.now, this.range, this.customDayStart);
    // ⚠️ 见类头注释第 2 条：今日必须用 queryByDay(..., true)，否则与首页今天的列表对不上
    const request: Promise<Task[]> = this.range === SEARCH_TODAY
      ? TaskDao.queryByDay(range.start, range.end, true)
      : TaskDao.queryByRange(range.start, range.end);

    request
      .then((rows: Task[]) => {
        if (token !== this.loadToken) {
          return;
        }
        this.rawTasks = rows;
        this.applyFilter();
        this.loaded = true;
      })
      .catch((err: BusinessError) => {
        if (token !== this.loadToken) {
          return;
        }
        this.loaded = true;
        Logger.error(TAG, `query failed (range=${this.range}): ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  /** **唯一**写 results 的地方。整体替换才触发重绘（@State 数组只认「被换掉」这一层） */
  private applyFilter(): void {
    this.results = filterTasks(this.rawTasks, this.currentFilter());
  }

  /**
   * 换时间范围：**重新查库**（不是内存过滤）。
   *
   * 顺带重读一次 Date.now()：页面开着跨过午夜时，三个窗口的边界都该跟着走。
   */
  private selectRange(next: number): void {
    if (next === SEARCH_CUSTOM) {
      this.pickCustomDate();
      return;
    }
    if (this.range === next) {
      return;
    }
    this.range = next;
    this.now = Date.now();
    this.reload();
  }

  /**
   * 关键词变化：**只重筛，不查库**。
   *
   * ⚠️ 这里只做「赋值 + applyFilter」，绝不能写成 `this.keyword = value.trim()` ——
   * 在 onChange 里改写用户的输入会让空格打不进去、光标乱跳。
   * 归一化（trim + 折叠大小写）只发生在 TaskFilter 内部判定的那一刻。
   */
  private onKeywordChange(value: string): void {
    this.keyword = value;
    this.applyFilter();
  }

  private selectStatus(next: number): void {
    if (this.status === next) {
      return;
    }
    this.status = next;
    this.applyFilter();
  }

  private selectPriority(next: number): void {
    if (this.priority === next) {
      return;
    }
    this.priority = next;
    this.applyFilter();
  }

  private selectCategory(next: number): void {
    if (this.categoryId === next) {
      return;
    }
    this.categoryId = next;
    this.applyFilter();
  }

  /**
   * 清空全部筛选条件（时间范围不动 —— 那是「看哪一段时间」，不是「筛选条件」）。
   *
   * 把 keyword 置空会让 TextInput 的 text 绑定变化，**进而回调一次 onChange('')**。
   * 那一次回调只是把同一个空串再赋一遍，收敛、不会像编辑页那样滚雪球
   * （那里滚雪球是因为 onChange 在更新一个被当作基准的派生值）。
   */
  private clearFilters(): void {
    this.keyword = '';
    this.status = FILTER_ANY;
    this.priority = FILTER_ANY;
    this.categoryId = FILTER_ANY;
    this.starredOnly = false;
    this.applyFilter();
  }

  private openDetail(taskId: number): void {
    this.pathStack.pushPathByName(ROUTE_TASK_DETAIL, new TaskRouteParam(taskId));
  }

  /**
   * ForEach 的 key。**必须与 Index.keyOf 同构**：key 要由**被渲染的字段**派生，
   * 只用 id 会因行复用而不刷新。以 id 打头 ⇒ 同一屏内不可能撞 ⇒ 不会静默丢行。
   *
   * 比 Index.keyOf 多一个 detail：本页把备注渲染出来了（见 TaskListItem.detail），
   * 渲染出来的字段就得进 key。⚠️ TaskListItem 的入参若变化，两处要一起改。
   */
  private rowKey(task: Task): string {
    return `${task.id}:${task.status}:${task.title}:${task.estimatedMinutes}:${task.priority}:`
      + `${task.actualStartTime}:${task.actualEndTime}:${task.deadline}:${task.detail}:${task.pinned}:${task.starred}`;
  }

  private emptyTitle(): Resource {
    if (this.rawTasks.length === 0) {
      // 「全部」窗口下没有任务 = 库里就是空的，说「这段时间里没有任务」很奇怪
      return this.range === SEARCH_ALL
        ? $r('app.string.search_no_task')
        : $r('app.string.search_window_empty');
    }
    return $r('app.string.search_empty');
  }

  private emptyHint(): Resource {
    if (this.rawTasks.length === 0) {
      return this.range === SEARCH_ALL
        ? $r('app.string.search_no_task_hint')
        : $r('app.string.search_window_empty_hint');
    }
    return $r('app.string.search_empty_hint');
  }

  // ---------------------------------------------------------------- @Builder（全部无参）

  /**
   * 搜索框 + 「筛选」开关，同一行。开关挨着输入框，是因为它俩是**互斥的两种用法**：
   * 调条件时看开关，打字时看结果（见类头注释第 3 条）。
   *
   * 行高钉死在 height_input：开关是常驻的，展开/折叠不该让下面那批 chip 的坐标跳来跳去。
   * 开关自身约 36vp < 48vp，撑不破；真要撑破了，是**看得见**的裁切，好过悄悄把结果区吃掉。
   */
  @Builder
  SearchRow() {
    Row() {
      TextInput({ text: this.keyword, placeholder: $r('app.string.search_placeholder') })
        .maxLength(MAX_KEYWORD_LENGTH)
        .height($r('app.float.height_input'))
        .layoutWeight(1)
        .onChange((value: string) => {
          this.onKeywordChange(value);
        })

      this.FilterToggle()
    }
    .width('100%')
    .height($r('app.float.height_input'))
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  /** 面板折叠开关。配色照抄 chip 的选中态：accent 底 + card_background 字 */
  @Builder
  FilterToggle() {
    Text(this.panelToggleText())
      .fontSize($r('app.float.font_caption'))
      .fontColor(this.panelToggleAccent() ? $r('app.color.card_background') : $r('app.color.text_primary'))
      .backgroundColor(this.panelToggleAccent() ? $r('app.color.accent') : $r('app.color.tag_background'))
      .borderRadius($r('app.float.radius_tag'))
      .padding({
        left: $r('app.float.spacing_medium'),
        right: $r('app.float.spacing_medium'),
        top: $r('app.float.spacing_small'),
        bottom: $r('app.float.spacing_small')
      })
      .margin({ left: $r('app.float.spacing_small') })
      .onClick(() => {
        this.togglePanel();
      })
  }

  /**
   * 时间范围。它排在最前，因为它是**唯一会重新查库**的那一维。
   *
   * ⚠️ key 里带上了选中态：ForEach 只重建 key 变了的项，而这里的 key（取值本身）
   * 恰恰是不随选中变的那个 —— 把选中态拼进 key 等于**强制**重建，
   * 不必去赌框架对「项内部读了 @State」的依赖追踪。
   * StatsPage.WindowSwitcher 就是为了这件事才干脆不用 ForEach 的。
   */
  @Builder
  RangeChips() {
    Column() {
      Text($r('app.string.filter_label_range'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ bottom: $r('app.float.spacing_xsmall') })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(RANGE_OPTIONS, (item: number) => {
          Text(rangeChipText(item))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.range === item ? $r('app.color.card_background') : $r('app.color.text_primary'))
            .backgroundColor(this.range === item ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_small')
            })
            .margin({
              right: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .onClick(() => {
              this.selectRange(item);
            })
        }, (item: number) => `range-${item}-${this.range === item}`)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  @Builder
  StatusChips() {
    Column() {
      Text($r('app.string.label_status'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ bottom: $r('app.float.spacing_xsmall') })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(STATUS_OPTIONS, (item: number) => {
          Text(statusChipText(item))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.status === item ? $r('app.color.card_background') : $r('app.color.text_primary'))
            .backgroundColor(this.status === item ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_small')
            })
            .margin({
              right: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .onClick(() => {
              this.selectStatus(item);
            })
        }, (item: number) => `status-${item}-${this.status === item}`)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  @Builder
  PriorityChips() {
    Column() {
      Text($r('app.string.label_priority'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ bottom: $r('app.float.spacing_xsmall') })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(PRIORITY_OPTIONS, (item: number) => {
          Text(priorityChipText(item))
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
            .margin({
              right: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .onClick(() => {
              this.selectPriority(item);
            })
        }, (item: number) => `priority-${item}-${this.priority === item}`)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  /** 这一排是 6 个（「全部」+ 五个内置分类），容器必须是 Flex + Wrap，理由见 RangeChips */
  @Builder
  CategoryChips() {
    Column() {
      Text($r('app.string.label_category'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ bottom: $r('app.float.spacing_xsmall') })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(CATEGORY_OPTIONS, (item: number) => {
          Text(categoryChipText(item))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.categoryId === item ? $r('app.color.card_background') : $r('app.color.text_primary'))
            .backgroundColor(this.categoryId === item ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_small')
            })
            .margin({
              right: $r('app.float.spacing_small'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .onClick(() => {
              this.selectCategory(item);
            })
        }, (item: number) => `category-${item}-${this.categoryId === item}`)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_small') })
  }

  /** 只在面板展开且有条件时出现。放右对齐的一行；折叠态下「还有条件没清」由开关的角标负责 */
  @Builder
  ClearRow() {
    Row() {
      Text($r('app.string.filter_clear'))
        .fontSize($r('app.float.font_small'))
        .fontColor($r('app.color.accent'))
        .onClick(() => {
          this.clearFilters();
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
    .margin({ bottom: $r('app.float.spacing_small') })
  }

  @Builder
  ResultList() {
    List() {
      ForEach(this.results, (task: Task) => {
        ListItem() {
          TaskListItem({
            title: task.title,
            status: task.status,
            estimatedMinutes: task.estimatedMinutes,
            priority: task.priority,
            completedLate: task.isCompletedLate(),
            deviationKind: calcDeviation(task.estimatedMinutes, task.actualStartTime, task.actualEndTime).kind,
            diffMinutes: calcDeviation(task.estimatedMinutes, task.actualStartTime, task.actualEndTime).diffMinutes,
            // 关键词可能是命中备注才搜出来的，不给提示的话这一行看着像误报
            detail: task.detail,
            pinned: task.pinned,
            starred: task.starred
          })
        }
        .margin({ bottom: $r('app.float.spacing_medium') })
        .onClick(() => {
          this.openDetail(task.id);
        })
      }, (task: Task) => this.rowKey(task))
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  /**
   * 空态。**两种「空」不是一回事**，文案必须分开：
   * 时间窗里根本没有任务（换个时间范围）／有条件但一条都没命中（放宽条件）。
   * 判据是 rawTasks.length 而不是「有没有设条件」—— 无条件时 results 恒等于 rawTasks，
   * 所以「有条件却没结果」这个分支只有真的筛掉了东西才会走到。
   *
   * 文案函数写成三元：Text 收 Resource，而两个 $r 都是字面量 key（Index.EmptyState 是先例）。
   */
  @Builder
  EmptyState() {
    Column() {
      Text(this.emptyTitle())
        .fontSize($r('app.float.font_subtitle'))
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: $r('app.float.spacing_small') })
      Text(this.emptyHint())
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_tertiary'))
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 只看星标 开关 */
  @Builder
  StarredChip() {
    Row() {
      Text($r('app.string.filter_starred_only'))
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.starredOnly ? $r('app.color.card_background') : $r('app.color.text_primary'))
        .backgroundColor(this.starredOnly ? $r('app.color.accent') : $r('app.color.tag_background'))
        .borderRadius($r('app.float.radius_tag'))
        .padding({
          left: $r('app.float.spacing_medium'),
          right: $r('app.float.spacing_medium'),
          top: $r('app.float.spacing_small'),
          bottom: $r('app.float.spacing_small')
        })
        .onClick(() => {
          this.starredOnly = !this.starredOnly;
          this.applyFilter();
        })
    }
    .width('100%')
    .margin({ bottom: $r('app.float.spacing_medium') })
  }

  build() {
    NavDestination() {
      Column() {
        this.SearchRow()

        // 折叠时四排 chip 与「清除条件」一起收起：结果区的高度是这一页最稀缺的资源，
        // 而「设过什么、还有没有条件」交给开关上的角标去记（panelToggleText）。
        if (this.panelOpen) {
          this.RangeChips()
          this.StarredChip()
          this.StatusChips()
          this.PriorityChips()
          this.CategoryChips()

          if (this.hasFilters()) {
            this.ClearRow()
          }
        }

        // 首次查询回来之前什么都不画（与首页/统计页同理），否则会先闪一下空态。
        // 不加 Scroll：里面是带上拉行为的 List，套起来会撞滚动嵌套限制
        if (this.loaded && this.results.length > 0) {
          Text($r('app.string.search_count', this.results.length))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Start)
            .margin({ bottom: $r('app.float.spacing_small') })
          this.ResultList()
        } else if (this.loaded) {
          this.EmptyState()
        }
      }
      .width('100%')
      .height('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.page_background'))
      .alignItems(HorizontalAlign.Start)
    }
    .title($r('app.string.search_title'))
    .onWillShow(() => {
      // onWillShow 是 Callback<void>（@since 12）。刻意不用 onShown：
      // 它的回调参数类型 VisibilityChangeReason 的枚举成员是 @since 21，超出本工程的 API 15。
      //
      // 从详情页返回后必须重查：详情页是由 Index 的 PageMap 构造的，它的 onChanged
      // 只回调到首页，**传不到本页**（TaskDetailPage.load 的注释记着同一件事），
      // 所以本页用「每次显示都自查」来兜底。顺带把跨午夜后的窗口边界也带走。
      this.now = Date.now();
      this.reload();
    })
  }
}
