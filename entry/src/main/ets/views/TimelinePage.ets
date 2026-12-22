import { BusinessError } from '@kit.BasicServicesKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import {
  dayRangeOf,
  DayRange,
  formatDate,
  formatDateTime,
  isSameDay,
  shiftDays,
  startOfDay,
  startOfTomorrow
} from '../common/TimeUtil';
import { moveTask, timelineTasks } from '../common/Timeline';
import { durationText, statusText } from '../model/TaskConstants';
import { Task } from '../model/Task';
import { ROUTE_TASK_DETAIL, ROUTE_TASK_EDIT, TaskRouteParam } from '../model/RouteName';
import { TaskDao } from '../data/TaskDao';

const TAG: string = 'TimelinePage';

/**
 * 每日时间轴 + 明日规划（需求 二.3 / 六·明日规划）。
 * 可以前后翻看任意一天（含明天）；按预计开始时间排出当天任务，支持上移/下移调整顺序，
 * 也能直接为正在看的那一天新建任务。
 */
@Component
export struct TimelinePage {
  pathStack: NavPathStack = new NavPathStack();
  onChanged: () => void = () => {};

  @State selectedDayStart: number = 0;
  @State tasks: Task[] = [];
  @State loaded: boolean = false;

  aboutToAppear(): void {
    this.selectedDayStart = startOfDay(Date.now());
    this.load();
  }

  private load(): void {
    const range: DayRange = dayRangeOf(this.selectedDayStart);
    const now: number = Date.now();
    // 取到「今天或所选日期」两者中较晚的零点之后，未来日期的任务也能被查到
    let end: number = startOfTomorrow(now);
    if (range.end > end) {
      end = range.end;
    }
    TaskDao.queryByRange(0, end)
      .then((rows: Task[]) => {
        this.tasks = timelineTasks(rows, range.start, range.end);
        this.loaded = true;
      })
      .catch((err: BusinessError) => {
        this.loaded = true;
        Logger.error(TAG, `query failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  private shiftDay(delta: number): void {
    this.selectedDayStart = startOfDay(shiftDays(this.selectedDayStart, delta));
    this.load();
  }

  private goToday(): void {
    this.selectedDayStart = startOfDay(Date.now());
    this.load();
  }

  private goTomorrow(): void {
    this.selectedDayStart = startOfDay(shiftDays(startOfDay(Date.now()), 1));
    this.load();
  }

  private isToday(): boolean {
    return isSameDay(this.selectedDayStart, Date.now());
  }

  private isTomorrow(): boolean {
    return isSameDay(this.selectedDayStart, shiftDays(startOfDay(Date.now()), 1));
  }

  private onNewTask(): void {
    const today: number = startOfDay(Date.now());
    const createTime: number = this.selectedDayStart === today ? 0 : this.selectedDayStart;
    this.pathStack.pushPathByName(ROUTE_TASK_EDIT, new TaskRouteParam(0, createTime));
  }

  private onMove(index: number, delta: number): void {
    const target: number = index + delta;
    if (target < 0 || target >= this.tasks.length) {
      return;
    }
    const next: Task[] = moveTask(this.tasks, index, delta);
    this.tasks = next;
    for (const task of next) {
      TaskDao.update(task).catch((err: BusinessError) => {
        Logger.error(TAG, `save order failed: ${err.code} ${err.message}`);
      });
    }
    this.onChanged();
  }

  private timeLabel(task: Task): string {
    if (task.planStartTime <= 0) {
      return '';
    }
    const full: string = formatDateTime(task.planStartTime);
    return full.length >= 16 ? full.substring(11, 16) : full;
  }

  build() {
    NavDestination() {
      Column() {
        Row() {
          Text($r('app.string.day_prev'))
            .fontSize($r('app.float.font_title'))
            .fontColor($r('app.color.accent'))
            .padding({ left: $r('app.float.spacing_small'), right: $r('app.float.spacing_small') })
            .onClick(() => {
              this.shiftDay(-1);
            })
          Text(formatDate(this.selectedDayStart))
            .fontSize($r('app.float.font_subtitle'))
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
          Text($r('app.string.day_next'))
            .fontSize($r('app.float.font_title'))
            .fontColor($r('app.color.accent'))
            .padding({ left: $r('app.float.spacing_small'), right: $r('app.float.spacing_small') })
            .onClick(() => {
              this.shiftDay(1);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row() {
          Text($r('app.string.action_today'))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.isToday() ? $r('app.color.card_background') : $r('app.color.accent'))
            .backgroundColor(this.isToday() ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_xsmall'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .margin({ right: $r('app.float.spacing_small') })
            .onClick(() => {
              this.goToday();
            })
          Text($r('app.string.action_tomorrow'))
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.isTomorrow() ? $r('app.color.card_background') : $r('app.color.accent'))
            .backgroundColor(this.isTomorrow() ? $r('app.color.accent') : $r('app.color.tag_background'))
            .borderRadius($r('app.float.radius_tag'))
            .padding({
              left: $r('app.float.spacing_medium'),
              right: $r('app.float.spacing_medium'),
              top: $r('app.float.spacing_xsmall'),
              bottom: $r('app.float.spacing_xsmall')
            })
            .onClick(() => {
              this.goTomorrow();
            })
        }
        .width('100%')
        .margin({ top: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_medium') })

        if (this.loaded && this.tasks.length === 0) {
          Column() {
            Text($r('app.string.timeline_empty'))
              .fontSize($r('app.float.font_body'))
              .fontColor($r('app.color.text_primary'))
              .margin({ bottom: $r('app.float.spacing_small') })
            Text($r('app.string.timeline_empty_hint'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_tertiary'))
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding($r('app.float.spacing_xlarge'))
          .alignItems(HorizontalAlign.Center)
          .layoutWeight(1)
        } else {
          List() {
            ForEach(this.tasks, (task: Task, index: number) => {
              ListItem() {
                Column() {
                  Row() {
                    if (task.planStartTime > 0) {
                      Text(this.timeLabel(task))
                        .fontSize($r('app.float.font_small'))
                        .fontColor($r('app.color.accent'))
                        .width('28%')
                    } else {
                      Text($r('app.string.timeline_unscheduled'))
                        .fontSize($r('app.float.font_small'))
                        .fontColor($r('app.color.text_tertiary'))
                        .width('28%')
                    }

                    Column() {
                      Text(task.title)
                        .fontSize($r('app.float.font_body'))
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                      Row() {
                        Text(statusText(task.status))
                          .fontSize($r('app.float.font_small'))
                          .fontColor($r('app.color.text_tertiary'))
                          .margin({ right: $r('app.float.spacing_small') })
                        Text(durationText(task.estimatedMinutes))
                          .fontSize($r('app.float.font_small'))
                          .fontColor($r('app.color.text_tertiary'))
                      }
                      .width('100%')
                      .margin({ top: $r('app.float.spacing_xsmall') })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    .onClick(() => {
                      this.pathStack.pushPathByName(ROUTE_TASK_DETAIL, new TaskRouteParam(task.id));
                    })

                    Text($r('app.string.timeline_move_up'))
                      .fontSize($r('app.float.font_small'))
                      .fontColor($r('app.color.text_secondary'))
                      .padding({ left: $r('app.float.spacing_small'), right: $r('app.float.spacing_small') })
                      .onClick(() => {
                        this.onMove(index, -1);
                      })
                    Text($r('app.string.timeline_move_down'))
                      .fontSize($r('app.float.font_small'))
                      .fontColor($r('app.color.text_secondary'))
                      .padding({ left: $r('app.float.spacing_small') })
                      .onClick(() => {
                        this.onMove(index, 1);
                      })
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                }
                .width('100%')
                .padding($r('app.float.spacing_large'))
                .backgroundColor($r('app.color.card_background'))
                .borderRadius($r('app.float.radius_card'))
              }
              .margin({ bottom: $r('app.float.spacing_small') })
            }, (task: Task) => `tl-${task.id}-${task.sortOrder}-${task.title}-${task.status}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        }

        Button($r('app.string.action_new_on_day'))
          .width('100%')
          .height($r('app.float.height_button'))
          .margin({ top: $r('app.float.spacing_medium') })
          .onClick(() => {
            this.onNewTask();
          })
      }
      .width('100%')
      .height('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.page_background'))
    }
    .title($r('app.string.timeline_title'))
    .onWillShow(() => {
      this.load();
    })
  }

}
