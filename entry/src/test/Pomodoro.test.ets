import { describe, it, expect } from '@ohos/hypium';
import {
  BREAK_MINUTES,
  FOCUS_MINUTES,
  pomodoroAt,
  PomodoroPhase,
  PomodoroState
} from '../main/ets/common/Pomodoro';

const MINUTE: number = 60000;

export default function pomodoroTest() {
  describe('Pomodoro', () => {

    it('starts_in_focus_with_full_25_minutes', 0, () => {
      const s: PomodoroState = pomodoroAt(0);
      expect(s.phase).assertEqual(PomodoroPhase.FOCUS);
      expect(s.remainingMinutes).assertEqual(FOCUS_MINUTES);
      expect(s.cycle).assertEqual(1);
    });

    it('negative_elapsed_is_treated_as_zero', 0, () => {
      const s: PomodoroState = pomodoroAt(-5 * MINUTE);
      expect(s.phase).assertEqual(PomodoroPhase.FOCUS);
      expect(s.remainingMinutes).assertEqual(FOCUS_MINUTES);
      expect(s.cycle).assertEqual(1);
    });

    it('focus_remaining_rounds_up_and_switches_to_break_at_25_minutes', 0, () => {
      const mid: PomodoroState = pomodoroAt(10 * MINUTE + 30 * 1000);
      expect(mid.phase).assertEqual(PomodoroPhase.FOCUS);
      // 还剩 14 分 30 秒 → 向上取整 15，不显示 14
      expect(mid.remainingMinutes).assertEqual(15);

      const justBefore: PomodoroState = pomodoroAt(25 * MINUTE - 1);
      expect(justBefore.phase).assertEqual(PomodoroPhase.FOCUS);
      expect(justBefore.remainingMinutes).assertEqual(1);

      const breakStart: PomodoroState = pomodoroAt(25 * MINUTE);
      expect(breakStart.phase).assertEqual(PomodoroPhase.BREAK);
      expect(breakStart.remainingMinutes).assertEqual(BREAK_MINUTES);
      expect(breakStart.cycle).assertEqual(1);
    });

    it('second_cycle_starts_after_30_minutes', 0, () => {
      const before: PomodoroState = pomodoroAt(30 * MINUTE - 1);
      expect(before.phase).assertEqual(PomodoroPhase.BREAK);
      expect(before.remainingMinutes).assertEqual(1);

      const second: PomodoroState = pomodoroAt(30 * MINUTE);
      expect(second.phase).assertEqual(PomodoroPhase.FOCUS);
      expect(second.remainingMinutes).assertEqual(FOCUS_MINUTES);
      expect(second.cycle).assertEqual(2);
    });
  });
}
