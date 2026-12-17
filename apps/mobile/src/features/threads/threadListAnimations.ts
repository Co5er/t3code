import { Easing, LinearTransition, ReduceMotion } from "react-native-reanimated";

export const THREAD_LIST_ROW_LAYOUT = LinearTransition.duration(180).reduceMotion(
  ReduceMotion.System,
);

// Run the disclosure and the rows below it on the same UI-thread curve.
export const PROJECT_FOLDER_MOTION = {
  duration: 220,
  easing: Easing.out(Easing.cubic),
  reduceMotion: ReduceMotion.System,
};
export const PROJECT_FOLDER_LAYOUT = LinearTransition.duration(PROJECT_FOLDER_MOTION.duration)
  .easing(PROJECT_FOLDER_MOTION.easing)
  .reduceMotion(PROJECT_FOLDER_MOTION.reduceMotion);
