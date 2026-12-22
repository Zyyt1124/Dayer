import { BusinessError } from '@kit.BasicServicesKit';
import { confirmDialog, showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { categoryText } from '../model/TaskConstants';
import { MAX_TAG_LENGTH, TagNameError, validateTagName } from '../common/TagRules';
import { Tag } from '../model/Tag';
import { TagDao } from '../data/TagDao';

const TAG: string = 'TagManagePage';

/**
 * 标签管理页（需求 一.1）：查看全部标签，新增 / 重命名 / 删除自定义标签。
 * 内置五大分类（id 1–5）只读展示、不可改名或删除。
 */
@Component
export struct TagManagePage {
  @State tags: Tag[] = [];
  @State inputName: string = '';
  /** 正在改名的自定义标签 id；0 = 新增模式 */
  @State editingId: number = 0;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    TagDao.listTags()
      .then((tags: Tag[]) => {
        this.tags = tags;
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `listTags failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  private nameExists(name: string, excludeId: number): boolean {
    for (const tag of this.tags) {
      if (tag.id !== excludeId && tag.name === name) {
        return true;
      }
    }
    return false;
  }

  private onSaveName(): void {
    const check: TagNameError = validateTagName(this.inputName);
    if (check === TagNameError.EMPTY) {
      showToast(this.getUIContext(), $r('app.string.error_tag_empty'));
      return;
    }
    if (check === TagNameError.TOO_LONG) {
      showToast(this.getUIContext(), $r('app.string.error_tag_too_long', MAX_TAG_LENGTH));
      return;
    }
    const name: string = this.inputName.trim();
    if (this.nameExists(name, this.editingId)) {
      showToast(this.getUIContext(), $r('app.string.error_tag_duplicate'));
      return;
    }
    if (this.editingId > 0) {
      TagDao.renameTag(this.editingId, name)
        .then((rows: number) => {
          if (rows <= 0) {
            showToast(this.getUIContext(), $r('app.string.tag_builtin_cannot_edit'));
          }
          this.resetInput();
          this.reload();
        })
        .catch((err: BusinessError) => {
          Logger.error(TAG, `renameTag failed: ${err.code} ${err.message}`);
          showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
        });
      return;
    }
    TagDao.addTag(name)
      .then(() => {
        showToast(this.getUIContext(), $r('app.string.toast_tag_added'));
        this.resetInput();
        this.reload();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `addTag failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.error_tag_duplicate'));
      });
  }

  private resetInput(): void {
    this.inputName = '';
    this.editingId = 0;
  }

  private onDeleteTag(tag: Tag): void {
    if (tag.builtin) {
      showToast(this.getUIContext(), $r('app.string.tag_builtin_cannot_edit'));
      return;
    }
    confirmDialog(this.getUIContext(),
      $r('app.string.dialog_delete_tag_title'),
      $r('app.string.dialog_delete_tag_message'),
      $r('app.string.dialog_confirm'),
      $r('app.string.dialog_cancel'),
      () => {
        TagDao.deleteTag(tag.id)
          .then(() => {
            showToast(this.getUIContext(), $r('app.string.toast_tag_deleted'));
            if (this.editingId === tag.id) {
              this.resetInput();
            }
            this.reload();
          })
          .catch((err: BusinessError) => {
            Logger.error(TAG, `deleteTag failed: ${err.code} ${err.message}`);
            showToast(this.getUIContext(), $r('app.string.toast_delete_failed'));
          });
      });
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {
          Column() {
            Text($r('app.string.placeholder_tag_input'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })

            TextInput({ text: this.inputName, placeholder: $r('app.string.placeholder_tag_input') })
              .maxLength(MAX_TAG_LENGTH)
              .height($r('app.float.height_input'))
              .onChange((value: string) => {
                this.inputName = value;
              })

            Button(this.editingId > 0 ? $r('app.string.action_save_tag') : $r('app.string.action_add_tag'))
              .width('100%')
              .height($r('app.float.height_button'))
              .margin({ top: $r('app.float.spacing_medium') })
              .onClick(() => {
                this.onSaveName();
              })

            if (this.editingId > 0) {
              Text($r('app.string.dialog_cancel'))
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_secondary'))
                .margin({ top: $r('app.float.spacing_small') })
                .onClick(() => {
                  this.resetInput();
                })
            }
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          Column() {
            ForEach(this.tags, (tag: Tag) => {
              Row() {
                Text(tag.builtin ? categoryText(tag.id - 1) : tag.name)
                  .fontSize($r('app.float.font_body'))
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)

                if (tag.builtin) {
                  Text($r('app.string.tag_builtin_cannot_edit'))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                } else {
                  Text($r('app.string.action_rename_tag'))
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.accent'))
                    .onClick(() => {
                      this.editingId = tag.id;
                      this.inputName = tag.name;
                    })

                  Text($r('app.string.action_delete_tag'))
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.deviation_over'))
                    .margin({ left: $r('app.float.spacing_large') })
                    .onClick(() => {
                      this.onDeleteTag(tag);
                    })
                }
              }
              .width('100%')
              .padding($r('app.float.spacing_medium'))
              .backgroundColor($r('app.color.card_background'))
              .borderRadius($r('app.float.radius_tag'))
              .margin({ bottom: $r('app.float.spacing_small') })
            }, (tag: Tag) => `tagrow-${tag.id}-${tag.name}`)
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
    .title($r('app.string.action_manage_tags'))
  }
}
