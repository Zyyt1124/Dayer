import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { CoachFeedback } from '../model/CoachFeedback';
import { DbHelper } from './DbHelper';
import { CoachFeedbackCol, TABLE_COACH_FEEDBACK } from './CoachFeedbackSchema';

const TAG: string = 'CoachFeedbackDao';

/**
 * 扫描上限，防止多年积累的数据把整表读进内存。正常使用永远够不到。
 *
 * ⚠️ 这里的截断比 TaskDao 那处**更值得警惕**：统计页拿这些行去数采纳 / 驳回，
 * 一旦触顶，计数会**静默偏小** —— 屏幕上显示的是一个偏小的数，而不是一个错误。
 * 本表每条建过的任务最多一行，离 1000 还差得远，记为已知取舍。
 */
const SCAN_LIMIT: number = 1000;

const QUERY_ALL_SQL: string =
  `SELECT * FROM ${TABLE_COACH_FEEDBACK} ` +
  `ORDER BY ${CoachFeedbackCol.CREATE_TIME} DESC LIMIT ${SCAN_LIMIT}`;

function toBucket(fb: CoachFeedback): relationalStore.ValuesBucket {
  const bucket: relationalStore.ValuesBucket = {};
  bucket[CoachFeedbackCol.TASK_ID] = fb.taskId;
  bucket[CoachFeedbackCol.CATEGORY_ID] = fb.categoryId;
  bucket[CoachFeedbackCol.SUGGESTED_MINUTES] = fb.suggestedMinutes;
  bucket[CoachFeedbackCol.CHOSEN_MINUTES] = fb.chosenMinutes;
  bucket[CoachFeedbackCol.OUTCOME] = fb.outcome;
  bucket[CoachFeedbackCol.CREATE_TIME] = fb.createTime;
  return bucket;
}

/**
 * 建议反馈的持久化访问。
 *
 * 沿用 TaskDao 定下的两条惯例：每个操作一个完整的 try/catch（捕获 → 记日志 → **原样上抛，不吞**，
 * 调用方仍要自己 .catch()），以及**单行操作不使用事务**。
 */
export class CoachFeedbackDao {

  /**
   * 写入一条表态。同一任务重复表态就地覆盖 —— 因为 task_id 是主键。
   *
   * 刻意用**一条** `insert(..., ON_CONFLICT_REPLACE)`，而不是「先 delete 再 insert」：
   * 后者是两行操作，中间失败会让用户那次表决**永久消失**（对「驳回本身也被记录」是直接的功能损失），
   * 而且它落在本工程「要么单行、要么得用事务」的缝里，不能借「不用事务」那条既有理由豁免。
   *
   * 已核过 SDK（@ohos.data.relationalStore.d.ts）：`ConflictResolution` 枚举与
   * `ON_CONFLICT_REPLACE = 5` 都是 @since 10，三参数重载 `insert(table, values, conflict)` 也是 @since 10，
   * 都在本工程的 API 15 之内。
   */
  static async replace(fb: CoachFeedback): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const rowId: number = await store.insert(TABLE_COACH_FEEDBACK, toBucket(fb),
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      if (rowId === -1) {
        // .d.ts 对这个重载明写「The row ID if the operation is successful. return -1 otherwise.」
        // 它**不抛异常**，所以不主动判就会变成一次静默失败 —— 而这张表存在的意义就是「记下来」。
        Logger.error(TAG, `insert coach feedback returned -1, task=${fb.taskId}`);
        return;
      }
      Logger.info(TAG, `coach feedback task=${fb.taskId} outcome=${fb.outcome} `
        + `suggested=${fb.suggestedMinutes} chosen=${fb.chosenMinutes}`);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `insert coach feedback failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 全部表态，按时间倒序 */
  static async queryAll(): Promise<CoachFeedback[]> {
    const rows: CoachFeedback[] = [];
    let rs: relationalStore.ResultSet | null = null;
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      rs = await store.querySql(QUERY_ALL_SQL, []);

      // 逐列显式取值而不用 getRow()：后者返回的 ValueType 联合里含 bigint/Uint8Array/Asset，
      // 每次读都要窄化。列下标取一次复用整轮循环。（与 TaskDao.queryTasks 同一条）
      const iTask: number = rs.getColumnIndex(CoachFeedbackCol.TASK_ID);
      const iCategory: number = rs.getColumnIndex(CoachFeedbackCol.CATEGORY_ID);
      const iSuggested: number = rs.getColumnIndex(CoachFeedbackCol.SUGGESTED_MINUTES);
      const iChosen: number = rs.getColumnIndex(CoachFeedbackCol.CHOSEN_MINUTES);
      const iOutcome: number = rs.getColumnIndex(CoachFeedbackCol.OUTCOME);
      const iCreate: number = rs.getColumnIndex(CoachFeedbackCol.CREATE_TIME);

      while (rs.goToNextRow()) {
        const fb: CoachFeedback = new CoachFeedback();
        fb.taskId = rs.getLong(iTask);
        fb.categoryId = rs.getLong(iCategory);
        fb.suggestedMinutes = rs.getLong(iSuggested);
        fb.chosenMinutes = rs.getLong(iChosen);
        fb.outcome = rs.getLong(iOutcome);
        fb.createTime = rs.getLong(iCreate);
        rows.push(fb);
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `query coach feedback failed: ${e.code} ${e.message}`);
      throw e as Error;
    } finally {
      // ResultSet 不会靠 GC 自动释放，必须显式关闭；关失败也只能记一笔，
      // 不能盖掉 try 里真正的查询异常。
      if (rs !== null) {
        try {
          rs.close();
        } catch (err) {
          const e: BusinessError = err as BusinessError;
          Logger.warn(TAG, `close resultSet failed: ${e.code} ${e.message}`);
        }
      }
    }
    return rows;
  }
}
