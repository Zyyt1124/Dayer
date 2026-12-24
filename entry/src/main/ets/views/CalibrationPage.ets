import { BusinessError } from '@kit.BasicServicesKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import { BiasResult, BiasSample } from '../common/EstimateBias';
import {
  buildCalibrationReport,
  CalibrationReport,
  CategoryBias,
  EstimateTrait,
  SizeBucket
} from '../common/CalibrationReport';
import { categoryText, ratioText } from '../model/TaskConstants';
import { HISTORY_LIMIT, TaskDao } from '../data/TaskDao';

const TAG: string = 'CalibrationPage';

function traitText(trait: EstimateTrait): Resource {
  if (trait === EstimateTrait.OPTIMISTIC) {
    return $r('app.string.calib_trait_optimistic');
  }
  if (trait === EstimateTrait.CONSERVATIVE) {
    return $r('app.string.calib_trait_conservative');
  }
  if (trait === EstimateTrait.ACCURATE) {
    return $r('app.string.calib_trait_accurate');
  }
  return $r('app.string.calib_trait_unknown');
}

function adviceText(trait: EstimateTrait): Resource {
  if (trait === EstimateTrait.OPTIMISTIC) {
    return $r('app.string.calib_advice_optimistic');
  }
  if (trait === EstimateTrait.CONSERVATIVE) {
    return $r('app.string.calib_advice_conservative');
  }
  if (trait === EstimateTrait.ACCURATE) {
    return $r('app.string.calib_advice_accurate');
  }
  return $r('app.string.calib_advice_not_ready');
}

function bucketLabel(code: string): Resource {
  if (code === 'short') {
    return $r('app.string.calib_bucket_short');
  }
  if (code === 'medium') {
    return $r('app.string.calib_bucket_medium');
  }
  return $r('app.string.calib_bucket_long');
}

/**
 * 估时校准报告：把「你到底估得准不准」当成一份体检报告摊开。
 * 不是普通的时长统计，而是：整体估时性格 + 按任务大小看偏差 + 按分类看偏差 + 校准建议。
 */
@Component
export struct CalibrationPage {
  @State report: CalibrationReport = buildCalibrationReport([]);
  @State loaded: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private load(): void {
    TaskDao.queryCompletedDurations(HISTORY_LIMIT)
      .then((samples: BiasSample[]) => {
        this.report = buildCalibrationReport(samples);
        this.loaded = true;
      })
      .catch((err: BusinessError) => {
        this.loaded = true;
        Logger.error(TAG, `load calibration samples failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_load_failed'));
      });
  }

  private tenths(bias: BiasResult): number {
    return Math.round(bias.medianRatio * 10);
  }

  /** 0.5x ~ 2.0x 映射成百分比 */
  private ratioToPct(ratio: number): number {
    const minRatio: number = 0.5;
    const maxRatio: number = 2.0;
    const clamped: number = ratio < minRatio ? minRatio : (ratio > maxRatio ? maxRatio : ratio);
    return Math.round((clamped - minRatio) / (maxRatio - minRatio) * 100);
  }

  private bandLeft(): string {
    return Math.min(100, this.ratioToPct(this.report.overall.ratioLow)).toString() + '%';
  }

  private bandWidth(): string {
    const left: number = Math.min(100, this.ratioToPct(this.report.overall.ratioLow));
    const width: number = Math.max(4, this.ratioToPct(this.report.overall.ratioHigh) - left);
    return Math.min(100 - left, width).toString() + '%';
  }

  private bandRight(): string {
    const left: number = Math.min(100, this.ratioToPct(this.report.overall.ratioLow));
    const width: number = Math.min(100 - left,
      Math.max(4, this.ratioToPct(this.report.overall.ratioHigh) - left));
    return Math.max(0, 100 - left - width).toString() + '%';
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {
          // 说明
          Text($r('app.string.calib_intro'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding($r('app.float.spacing_large'))
            .backgroundColor($r('app.color.card_background'))
            .borderRadius($r('app.float.radius_card'))
            .margin({ bottom: $r('app.float.spacing_large') })

          // 整体估时体检
          Column() {
            Text($r('app.string.calib_overall_title'))
              .fontSize($r('app.float.font_subtitle'))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_medium') })

            if (this.report.overall.ready) {
              Row() {
                Column() {
                  Text($r('app.string.calib_ratio_label'))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                  Text(ratioText(this.tenths(this.report.overall)))
                    .fontSize($r('app.float.font_title'))
                    .fontColor($r('app.color.accent'))
                    .margin({ top: $r('app.float.spacing_xsmall') })
                }
                .alignItems(HorizontalAlign.Start)

                Column() {
                  Text($r('app.string.calib_trait_label'))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                  Text(traitText(this.report.trait))
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.text_primary'))
                    .margin({ top: $r('app.float.spacing_xsmall') })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: $r('app.float.spacing_xlarge') })
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)

              // 分布区间条：把第一四分位到第三四分位画在 0.5x ~ 2.0x 刻度上
              Row() {
                Blank().width(this.bandLeft()).height(10)
                Row().width(this.bandWidth()).height(10)
                  .backgroundColor($r('app.color.accent')).borderRadius(5)
                Blank().width(this.bandRight()).height(10)
              }
              .width('100%')
              .height(10)
              .backgroundColor($r('app.color.tag_background'))
              .borderRadius(5)
              .margin({ top: $r('app.float.spacing_medium') })

              Text($r('app.string.calib_axis_hint'))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .margin({ top: $r('app.float.spacing_xsmall') })

              Text($r('app.string.calib_basis', this.report.overall.sampleCount))
                .fontSize($r('app.float.font_small'))
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .margin({ top: $r('app.float.spacing_small') })
            } else {
              Text($r('app.string.calib_not_ready'))
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
            }
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          // 按任务大小看
          Column() {
            Text($r('app.string.calib_bucket_title'))
              .fontSize($r('app.float.font_subtitle'))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_medium') })
            ForEach(this.report.buckets, (item: SizeBucket) => {
              Row() {
                Text(bucketLabel(item.code))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                if (item.bias.ready) {
                  Text(ratioText(this.tenths(item.bias)))
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.accent'))
                    .margin({ right: $r('app.float.spacing_small') })
                  Text($r('app.string.calib_sample_count', item.bias.sampleCount))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                } else {
                  Text($r('app.string.calib_no_data'))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ bottom: $r('app.float.spacing_small') })
            }, (item: SizeBucket) => `bucket-${item.code}-${item.bias.ready}-${item.bias.sampleCount}`)
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          // 按分类看
          Column() {
            Text($r('app.string.calib_category_title'))
              .fontSize($r('app.float.font_subtitle'))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_medium') })
            ForEach(this.report.categories, (item: CategoryBias) => {
              Row() {
                Text(categoryText(item.categoryId))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                if (item.bias.ready) {
                  Text(ratioText(this.tenths(item.bias)))
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.accent'))
                    .margin({ right: $r('app.float.spacing_small') })
                  Text($r('app.string.calib_sample_count', item.bias.sampleCount))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                } else {
                  Text($r('app.string.calib_no_data'))
                    .fontSize($r('app.float.font_small'))
                    .fontColor($r('app.color.text_tertiary'))
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ bottom: $r('app.float.spacing_small') })
            }, (item: CategoryBias) => `cat-${item.categoryId}-${item.bias.ready}-${item.bias.sampleCount}`)
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          // 校准建议
          Column() {
            Text($r('app.string.calib_advice_title'))
              .fontSize($r('app.float.font_subtitle'))
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })
            Text(adviceText(this.report.trait))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_medium') })

          Text($r('app.string.calib_source_note'))
            .fontSize($r('app.float.font_small'))
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ bottom: $r('app.float.spacing_large') })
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
    .title($r('app.string.calibration_title'))
    .onWillShow(() => {
      this.load();
    })
  }
}
