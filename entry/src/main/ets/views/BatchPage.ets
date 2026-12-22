import { BusinessError } from '@kit.BasicServicesKit';
import { confirmDialog, showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { startOfTomorrow } from '../common/TimeUtil';
import { applyComplete, applyPostponeDays, nextOccurrence } from '../common/TaskFlow';
import { categoryText, priorityText, statusText } from '../model/TaskConstants';
import { Tag } from '../model/Tag';
import { Task } from '../model/Task';
import { TaskDao } from '../data/TaskDao';
import { TagDao } from '../data/TagDao';

const TAG: string = 'BatchPage';

/** 批量操作类型 */
enum BatchAction {
  COMPLETE = 0,
  ARCHIVE = 1,
  PIN = 2,
  STAR = 3,
  POSTPONE = 4
}

/**
 * 批量任务管理（需求 三.1）：点选多个任务，统一完成 / 置顶 / 星标 / 归档 / 延后 / 删除 / 加标签。
 */
@Component
export struct BatchPage {
  onChanged: () => void = () => {};

  @State tasks: Task[] = [];
  @State selectedIds: number[] = [];
  @State loaded: boolean = false;
  @State showTagPicker: boolean = false;
  @State tags: Tag[] = [];

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    const end: number = startOfTomorrow(Date.now());
    TaskDao.queryByRange(0, end)
      .then((rows: Task[]) => {
        this.tasks = rows;
        this.loaded = true;
        // 清掉已经不在列表里的选择
        const kept: number[] = [];
        for (const id of this.selectedIds) {
          for (const task of rows) {
            if (task.id === id) {
              kept.push(id);
              break;
            }
          }
        }
        this.selectedIds = kept;
      })
      .catch((err: BusinessError) => {
        this.loaded = true;
        Logger.error(TAG, `query failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  private isSelected(id: number): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  private toggle(id: number): void {
    const next: number[] = [];
    let removed: boolean = false;
    for (const item of this.selectedIds) {
      if (item === id) {
        removed = true;
      } else {
        next.push(item);
      }
    }
    if (!removed) {
      next.push(id);
    }
    this.selectedIds = next;
  }

  private selectedTasks(): Task[] {
    const out: Task[] = [];
    for (const task of this.tasks) {
      if (this.isSelected(task.id)) {
        out.push(task);
      }
    }
    return out;
  }

  private async runAction(action: BatchAction): Promise<void> {
    const list: Task[] = this.selectedTasks();
    if (list.length === 0) {
      return;
    }
    const now: number = Date.now();
    let ok: number = 0;
    for (const task of list) {
      try {
        if (action === BatchAction.COMPLETE) {
          if (applyComplete(task, now)) {
            await TaskDao.update(task);
            ok++;
            const next: Task | null = nextOccurrence(task, now);
            if (next !== null) {
              const rowId: number = await TaskDao.insert(next);
              try {
                await TagDao.copyTaskTags(task.id, rowId);
              } catch (err) {
                Logger.warn(TAG, `copy tags failed: ${(err as BusinessError).code}`);
              }
            }
          }
        } else if (action === BatchAction.ARCHIVE) {
          task.archived = true;
          await TaskDao.update(task);
          ok++;
        } else if (action === BatchAction.PIN) {
          task.pinned = true;
          await TaskDao.update(task);
          ok++;
        } else if (action === BatchAction.STAR) {
          task.starred = true;
          await TaskDao.update(task);
          ok++;
        } else if (action === BatchAction.POSTPONE) {
          if (applyPostponeDays(task, 1)) {
            await TaskDao.update(task);
            ok++;
          }
        }
      } catch (err) {
        const e: BusinessError = err as BusinessError;
        Logger.error(TAG, `batch action ${action} failed on task ${task.id}: ${e.code} ${e.message}`);
      }
    }
    if (ok > 0) {
      showToast(this.getUIContext(), $r('app.string.batch_done', ok));
    } else if (action === BatchAction.POSTPONE) {
      // 没有截止/开始时间的任务无法延后，但不算失败
      showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
    }
    this.selectedIds = [];
    this.showTagPicker = false;
    this.reload();
    this.onChanged();
  }

  private onDelete(): void {
    const list: Task[] = this.selectedTasks();
    if (list.length === 0) {
      return;
    }
    confirmDialog(this.getUIContext(),
      $r('app.string.batch_confirm_delete_title'),
      $r('app.string.batch_confirm_delete_msg', list.length),
      $r('app.string.dialog_confirm'),
      $r('app.string.dialog_cancel'),
      () => {
        this.doBatchDelete(list);
      });
  }

  private async doBatchDelete(list: Task[]): Promise<void> {
    let ok: number = 0;
    for (const task of list) {
      try {
        await TaskDao.remove(task.id);
        ok++;
      } catch (err) {
        const e: BusinessError = err as BusinessError;
        Logger.error(TAG, `batch delete failed on task ${task.id}: ${e.code} ${e.message}`);
      }
    }
    showToast(this.getUIContext(), $r('app.string.batch_done', ok));
    this.selectedIds = [];
    this.reload();
    this.onChanged();
  }

  private onPickTag(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
    this.showTagPicker = !this.showTagPicker;
    if (this.showTagPicker && this.tags.length === 0) {
      TagDao.listTags()
        .then((tags: Tag[]) => {
          this.tags = tags;
        })
        .catch((err: BusinessError) => {
          Logger.error(TAG, `listTags failed: ${err.code} ${err.message}`);
        });
    }
  }

  private async applyTag(tagId: number): Promise<void> {
    const ids: number[] = this.selectedIds;
    try {
      await TagDao.addTagToTasks(ids, tagId);
      showToast(this.getUIContext(), $r('app.string.batch_done', ids.length));
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `addTagToTasks failed: ${e.code} ${e.message}`);
      showToast(this.getUIContext(), $r('app.string.batch_failed'));
    }
    this.showTagPicker = false;
    this.selectedIds = [];
    this.reload();
    this.onChanged();
  }

  build() {
    NavDestination() {
      Column() {
        Text($r('app.string.batch_hint'))
          .fontSize($r('app.float.font_small'))
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })

        Text($r('app.string.batch_selected', this.selectedIds.length))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.accent'))
          .width('100%')
          .margin({ bottom: $r('app.float.spacing_small') })

        // 批量动作
        Flex({ wrap: FlexWrap.Wrap }) {
          Button($r('app.string.batch_complete'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.runAction(BatchAction.COMPLETE);
            })
          Button($r('app.string.batch_pin'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.runAction(BatchAction.PIN);
            })
          Button($r('app.string.batch_star'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.runAction(BatchAction.STAR);
            })
          Button($r('app.string.batch_archive'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.runAction(BatchAction.ARCHIVE);
            })
          Button($r('app.string.batch_postpone'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.runAction(BatchAction.POSTPONE);
            })
          Button($r('app.string.batch_add_tag'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_primary'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.onPickTag();
            })
          Button($r('app.string.batch_delete'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.deviation_over'))
            .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.onDelete();
            })
          Button($r('app.string.batch_clear'))
            .height($r('app.float.height_button'))
            .fontSize($r('app.float.font_caption'))
            .backgroundColor($r('app.color.tag_background'))
            .fontColor($r('app.color.text_secondary'))
            .margin({ bottom: $r('app.float.spacing_small') })
            .onClick(() => {
              this.selectedIds = [];
            })
        }
        .width('100%')

        if (this.showTagPicker) {
          Column() {
            Text($r('app.string.batch_pick_tag'))
              .fontSize($r('app.float.font_small'))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.tags, (tag: Tag) => {
                Text(tag.builtin ? categoryText(tag.id - 1) : tag.name)
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_primary'))
                  .backgroundColor($r('app.color.tag_background'))
                  .borderRadius($r('app.float.radius_tag'))
                  .padding({
                    left: $r('app.float.spacing_medium'),
                    right: $r('app.float.spacing_medium'),
                    top: $r('app.float.spacing_small'),
                    bottom: $r('app.float.spacing_small')
                  })
                  .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
                  .onClick(() => {
                    this.applyTag(tag.id);
                  })
              }, (tag: Tag) => `btag-${tag.id}-${tag.name}`)
            }
            .width('100%')
          }
          .width('100%')
          .padding($r('app.float.spacing_medium'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_tag'))
          .margin({ bottom: $r('app.float.spacing_small') })
        }

        if (this.loaded && this.tasks.length === 0) {
          Text($r('app.string.batch_empty'))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: $r('app.float.spacing_xlarge') })
        } else {
          List() {
            ForEach(this.tasks, (task: Task) => {
              ListItem() {
                Row() {
                  Text(this.isSelected(task.id) ? '✓' : '○')
                    .fontSize($r('app.float.font_title'))
                    .fontColor(this.isSelected(task.id) ? $r('app.color.accent') : $r('app.color.text_tertiary'))
                    .margin({ right: $r('app.float.spacing_medium') })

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
                      Text(priorityText(task.priority))
                        .fontSize($r('app.float.font_small'))
                        .fontColor($r('app.color.text_tertiary'))
                        .margin({ right: $r('app.float.spacing_small') })
                      Text(categoryText(task.categoryId))
                        .fontSize($r('app.float.font_small'))
                        .fontColor($r('app.color.text_tertiary'))
                    }
                    .width('100%')
                    .margin({ top: $r('app.float.spacing_xsmall') })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding($r('app.float.spacing_medium'))
                .backgroundColor($r('app.color.card_background'))
                .borderRadius($r('app.float.radius_card'))
                .alignItems(VerticalAlign.Center)
                .onClick(() => {
                  this.toggle(task.id);
                })
              }
              .margin({ bottom: $r('app.float.spacing_small') })
            }, (task: Task) => `batch-${task.id}-${task.title}-${task.status}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .margin({ top: $r('app.float.spacing_small') })
        }
      }
      .width('100%')
      .height('100%')
      .padding($r('app.float.spacing_large'))
      .backgroundColor($r('app.color.page_background'))
    }
    .title($r('app.string.batch_title'))
  }
}
