# Changelog

All notable changes to PreWorkout iOS are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.4.0]

### Added

- Apple Watch app: follows the workout running on the iPhone, with heart rate, start timer, finish set, skip rest, pause and finish workout.
- During a workout, each exercise shows what you did last time and fills it in (switch in Preferences).

### Fixed

- "Remove not started" no longer deletes sets you already logged.
- An activity can be moved to another day in "Edit activity".
- The "Up next" card during a workout can be tapped: it opens the next set during a rest and goes to the next exercise after one is done.
- "Add entry" in nutrition starts with the values the day already has, so saving no longer clears the ones left empty.
- Tapping an exercise row in the plan editor no longer deletes the exercise, and a failed save is always visible.
- The Workouts tab shows changes made on other tabs.
- Swiping down no longer drops what you typed in an activity, a day note or a nutrition entry.
- The date of a weight that comes only from Apple Health is read-only, so no copy is created.
- Calendar activities are available offline, and pull to refresh loads them again.
- A long note in a session no longer stops the workout from being saved, also for workouts already waiting to sync.
- The last exercise dataset cannot be turned off, because that turned all of them on again.
- The exercise editor stops at the maximum name, family and description length.
- An exercise added during a workout starts with last time's reps and distance.
- Timed exercises you just created are timed on the watch too.
- The watch stops recording when a workout without exercises is discarded, when the workout ends while it asks for Health access, and when another app takes over the recording.
- Switching person no longer ends the workout on the watch.

## [0.3.2] - 2026-12-26

### Changed

- Multi-line note fields have a Done button above the keyboard.

### Fixed

- A screen no longer jumps back or closes its sheet when changes start or finish waiting to sync.
- Smoother switching after starting, saving and discarding a workout.
- The tab bar looks the same on every tab.

## [0.3.1] - 2026-12-26

### Changed

- The screen after finishing a workout opens as a sheet, with "Keep training" and "Save" at the top.

### Fixed

- "Save workout" can no longer be hidden under the tab bar or the keyboard.
- The keyboard's Done button closes the keyboard from any field.

## [0.3.0] - 2026-12-26

### Added

- Changes the server refuses are listed with the reason, to retry or discard, instead of being dropped.
- The workout duration can be corrected on the finish screen.
- "Share diagnostics" switch in Settings turns off error reports and usage analytics.

### Changed

- Apple Health consent is asked per account, so you may need to connect again.
- The rest screen no longer reacts to sideways swipes.
- The daily calorie goal must be between 500 and 20,000 kcal.
- The app loads less at launch and the Today weight chart draws faster.
- Unreadable server answers and failed syncs are reported in diagnostics, without personal data.

### Fixed

- "Save workout" is no longer hidden under the tab bar.
- The calendar opens for accounts that never saved activity categories.
- A stored birth date no longer blocks saving the profile.
- Reps are no longer clipped while their number changes.
- A workout can no longer be dated in the future.
- Offline changes are kept and sent in order, and are not mixed between accounts.
- Apple Health data is only synced to your own profile, and syncing no longer removes or duplicates entries by mistake.
- Numbers with decimal separators are read correctly.

## [0.2.0] - 2026-12-08

### Added

- When the same diary or calendar entry exists twice after syncing, both versions are shown side by side: keep the one you want and drop the other. Identical copies merge into one entry on their own.
- Training plans: create a plan from scratch or from a saved workout, with days and target sets, and open it from the Workouts tab.
- When your exercise sets or hidden exercises leave the exercise picker empty, it says what it is hiding instead of showing a blank screen.

### Changed

- Nutrition entries in the diary can be edited in place, and the daily goal is set in one place.
- All interface texts now come from a single English source catalogue, so the Polish and English versions stay in step.

### Fixed

- Edits made without a connection to an exercise's alternative names or hidden state are now sent once the exercise itself has been created, instead of being lost when the connection returns.

## [0.1.20] - 2026-12-05

### Added

- Today tab as the opening screen: calories and macros against the daily goal, today's steps, weight trend, last workout, and a 12-week heatmap, with a Start workout button at the bottom.
- Two-way Apple Health sync for weight, calories, macros, steps, and workouts, running automatically when the app opens and in the background.
- Data source priority in Preferences: Health, PreWorkout, or Keep both. With Keep both, a day with different values shows a conflict icon.
- Steps views: an hourly chart like the Health app for the day, plus week and month views with averages.
- Workouts from Health appear in history and the calendar. PreWorkout workouts are written to Health with duration only, without calories.

### Changed

- The Live tab is removed from the tab bar. A live workout opens in the first tab, and the button changes to Back to workout while a workout is running.

### Removed

- Workout share cards.

## [0.1.19] - 2026-12-05

### Fixed

- Archive signing pinned to the Apple Distribution identity.

## [0.1.18] - 2026-12-05

### Fixed

- Sentry dSYM upload in CI uses the Sentry CLI.

## [0.1.17] - 2026-12-05

### Added

- Today tab: calories and macros against the daily goal, today's steps, the 7-day weight trend, the last workout, and a 12-week heatmap, with a Start workout button that opens a live session (Back to workout while one is running).
- Expanded two-way Apple Health sync: nutrition, steps, and workouts sync in both directions alongside weight, automatically after the app opens. PreWorkout workouts appear in Health with duration only; workouts recorded by other apps appear in history and on the calendar.
- Data source priority in Settings > Preferences: Health, PreWorkout, or Keep both. With Keep both, a day where weight or nutrition differs shows a conflict icon; with PreWorkout, only PreWorkout's own Health entries are replaced or deleted.
- Steps detail views: hourly bars for the day with a 7-day average, and daily bars with an average for week and month.

### Removed

- Workout sharing from the workout summary and from past workouts in history.

## [0.1.16] - 2026-12-03

### Added

- Profile as the place for your data, goals, and account, with Settings split into Preferences (workout, language, battery) and General (account, Health, about).
- Body tab nutrition section showing calories, protein, carbohydrates, and fat from the diary against the daily goal.
- Workout share cards on the workout summary and on past workouts in history: muscles worked, weekly streak with a 12-week heatmap as of that workout's date, and a minimal time and volume card.

### Changed

- On the weight chart, Health measurements are cyan dots instead of crosses.

### Fixed

- A paused live workout can be finished or discarded, not just resumed.
- On the workout summary, the Save button no longer hides under the tab bar.

## [0.1.15] - 2026-12-03

### Added

- Battery saver, on by default: during a workout the background gradient fades smoothly to a black screen.
- Keep screen on during a workout, also on by default.
- Black launch screen, so the app no longer flashes a white background in system light mode.

## [0.1.14] - 2026-12-02

### Fixed

- The weight list and chart are back to the previous behavior: no empty days are filled in, and gap handling is unchanged from 0.1.12.

## [0.1.13] - 2026-12-02

### Added

- The set and session timer keeps running when you switch exercises, including in the background. A chip shows where it is running, and a tap takes you back to it.
- The live start screen shows your last workout to repeat, a list of earlier ones, and a default rest picker.
- An exercise can be hidden in its details so it no longer appears in the live workout picker; hidden exercises stay in the exercise list with a Hidden badge.

### Changed

- The weight list shows every day from your first entry, including empty ones. The chart no longer connects measurements across months without data.
- In the workout menu, Finish and Discard sit together, and the workout settings (rest, haptics, sound, timer mode) moved into their own group.

### Removed

- The Sources section from exercise details.

## [0.1.12] - 2026-11-27

### Fixed

- 503 and network errors are treated as retryable, and raw driver messages are hidden.

## [0.1.11] - 2026-11-26

### Added

- Stopwatch, countdown, and manual modes for timed sets.

### Fixed

- The finish-workout screen layout, and empty workout sessions can be saved.
- Navigation and tab bar glitches.

## [0.1.10] - 2026-11-26

### Added

- Birth date picked from a date picker instead of typing an age.

### Changed

- Numeric inputs are validated, and bad stored data is tolerated instead of breaking the affected value.

### Fixed

- Health weight sync resumes after background network drops.
- The weight entries list is paginated.

## [0.1.9] - 2026-11-26

### Added

- Onboarding and exercise-search signals in the anonymous product analytics.

### Removed

- Noisy analytics signals that were dropped from the product analytics.

## [0.1.8] - 2026-11-26

### Added

- Sentry crash reporting, with dSYM upload from CI.
- Anonymous TelemetryDeck product analytics based on feature signals.

## [0.1.7] - 2026-11-26

### Added

- The calendar has its own tab, with month and week views, activities, and day notes.
- Offline saving: a workout, weight, and profile changes can be saved without a connection and upload when the network returns.

### Changed

- The weight chart zooms to your values and averages longer ranges, like the Health app.
- Weight sync with Health shows progress, and every entry shows whether it came from the app or from an import.
- A consistent profile layout: tap the card at the top to edit, with weight, BMI, and the daily goal in the Body tab.

## [0.1.6] - 2026-11-26

### Added

- New Session type: a time block, e.g. 40 minutes of handstand practice, with an attempts counter and a note.
- Times everywhere as minutes and seconds (1:30, 1:05:00), set with easy wheels.
- A Restore button brings a skipped exercise back in one tap.
- Optional last name in the profile; the activity level and calculator data are saved to the account.
- A clearer sign-in screen that shows what the app is for.
- A calendar that marks the days you trained.
- A weight chart and two-way sync with the Health app.
- A What's new screen in Profile.
- Faster start: the app opens instantly from data stored on the phone and refreshes in the background only when something has changed.

### Changed

- Timed sets save themselves when you tap Stop, and the rest timer starts right away.
- "One more set" adds the next set instead of starting over from set 1.
- Choosing where to add an exercise is a clear sheet, and confirmations sit in the middle of the screen.

### Fixed

- The - / + buttons no longer open the set sheet or fire while you swipe between exercises.
- The workout clock stays on one line past one hour, also in the Dynamic Island.

## [0.1.5] - 2026-11-26

### Added

- Sign in with Apple and your own account.
- Sign out and delete your account in Settings.

## [0.1.4] - 2026-11-20

### Added

- Combos with separate reps for each movement, e.g. 1 / 5 / 1.

### Changed

- The calculator tells you which field is missing.
- A daily goal without all macros filled in shows just kcal.

### Fixed

- Deleting the daily goal works without an error.

## [0.1.3] - 2026-11-20

### Fixed

- The app no longer closes after saving a live workout.

## [0.1.2] - 2026-11-20

### Added

- Pick which exercise sets you use: Calisthenics, Gym, or your own.

### Changed

- The calorie calculator starts from empty fields and remembers your data on the phone.
- Simpler choosing and turning off of a calorie plan.

## [0.1.1] - 2026-11-20

### Added

- A new live workout screen: big rep count, one main action, and a clear Now vs Done.
- A dedicated Live tab with a quick Repeat workout action.

## [0.1.0] - 2026-11-19

### Added

- First iPhone version: workouts, exercises, calories, and profile.
- Live workouts with a rest timer, supersets, and a Lock Screen Live Activity.
- Polish and English, following the per-app language in iOS Settings.
