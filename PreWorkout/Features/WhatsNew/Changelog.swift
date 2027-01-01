import Foundation

/// User-facing release notes bundled with the app (pl + en). Newest first.
/// One entry per App Store / TestFlight version (`MARKETING_VERSION`).
/// Keep in sync with `MARKETING_VERSION` in project.yml and changelog.md:
/// every released version needs an entry in all three, and the release
/// workflow fails when the tag and the three sources disagree.
/// `highlight` items can appear in the "What's new" sheet after an update;
/// the rest only show in Profile › What's new. How to add one: docs/WHATS_NEW.md.
struct ChangelogEntry: Identifiable {
    let version: String
    /// YYYY-MM-DD release day; nil while unreleased.
    let date: String?
    let items: [ChangelogItem]
    var id: String { version }
}

struct ChangelogItem: Identifiable {
    let highlight: Bool
    let icon: String
    let pl: String
    let en: String
    var id: String { pl }

    var text: String { Changelog.usesPolish ? pl : en }

    static func big(_ icon: String, _ pl: String, _ en: String) -> ChangelogItem {
        ChangelogItem(highlight: true, icon: icon, pl: pl, en: en)
    }

    static func small(_ icon: String, _ pl: String, _ en: String) -> ChangelogItem {
        ChangelogItem(highlight: false, icon: icon, pl: pl, en: en)
    }
}

enum Changelog {
    /// Follows the per-app language (Settings › PreWorkout › Language).
    static var usesPolish: Bool {
        (Bundle.main.preferredLocalizations.first ?? "pl").hasPrefix("pl")
    }

    static let entries: [ChangelogEntry] = [
        ChangelogEntry(version: "0.4.0", date: "2027-01-01", items: [
            .big("applewatch", "Aplikacja na Apple Watch: tętno, serie, przerwy i zakończenie treningu z nadgarstka",
                 "Apple Watch app: heart rate, sets, rest and finishing the workout from your wrist"),
            .big("clock.arrow.circlepath", "W trakcie treningu widzisz, co było ostatnio, i masz to już wpisane",
                 "During a workout you see what you did last time, already filled in"),
            .small("trash.slash", "Usuwanie nierozpoczętych ćwiczeń nie kasuje zapisanych serii",
                   "Removing exercises you haven't started keeps your logged sets"),
            .small("calendar", "Datę aktywności w kalendarzu można zmienić",
                   "You can change the date of a calendar activity"),
            .small("arrow.right.circle", "Karta „Następne” w treningu reaguje na dotknięcie",
                   "The Up next card in a workout can be tapped"),
            .small("fork.knife", "Dodawanie wpisu żywienia nie kasuje wartości zapisanych tego dnia",
                   "Adding a nutrition entry keeps the values already logged that day"),
        ]),
        ChangelogEntry(version: "0.3.2", date: "2026-12-26", items: [
            .big("rectangle.stack", "Płynniejsze przełączanie ekranów: nic nie zamyka się ani nie wraca na początek podczas synchronizacji",
                 "Smoother screen switching: nothing closes or jumps back while changes sync"),
            .small("keyboard.chevron.compact.down", "Pola notatek mają przycisk Gotowe nad klawiaturą",
                   "Note fields have a Done button above the keyboard"),
        ]),
        ChangelogEntry(version: "0.3.1", date: "2026-12-26", items: [
            .big("checkmark.circle", "Nowy ekran zakończenia treningu: Zapisz i Trenuj dalej są zawsze na górze, nic ich nie zasłania",
                 "New finish screen: Save and Keep training are always at the top, with nothing covering them"),
            .small("keyboard.chevron.compact.down", "Przycisk Gotowe zamyka klawiaturę w każdym polu",
                   "Done closes the keyboard from any field"),
        ]),
        ChangelogEntry(version: "0.3.0", date: "2026-12-26", items: [
            .big("arrow.triangle.2.circlepath", "Pewniejsza praca bez sieci: zmiany czekają i wysyłają się po kolei, a odrzucone zobaczysz na liście, żeby je ponowić albo usunąć",
                 "More reliable offline: changes wait and send in order, and refused ones are listed so you can retry or discard them"),
            .big("heart", "Poprawki synchronizacji z Apple Health: dane trafiają tylko na twój profil. Możliwe, że trzeba będzie połączyć ponownie",
                 "Apple Health sync fixes: data only goes to your own profile. You may need to connect again"),
            .small("checkmark.circle", "Przycisk Zapisz trening nie chowa się już pod paskiem zakładek, a czas treningu można poprawić",
                   "Save workout is no longer hidden under the tab bar, and you can correct the duration"),
            .small("calendar", "Kalendarz otwiera się poprawnie, a zapisana data urodzenia nie blokuje profilu",
                   "The calendar opens correctly, and a saved birth date no longer blocks the profile"),
            .small("number", "Poprawione wpisywanie liczb i przycinane powtórzenia; na ekranie przerwy nie działa już przesuwanie w bok",
                   "Fixed number entry and clipped reps; the rest screen no longer reacts to sideways swipes"),
            .small("hand.raised", "W Ustawieniach możesz wyłączyć udostępnianie diagnostyki",
                   "You can turn off diagnostics sharing in Settings"),
        ]),
        ChangelogEntry(version: "0.2.0", date: "2026-12-08", items: [
            .big("arrow.left.arrow.right", "Gdy po synchronizacji ten sam wpis dziennika albo kalendarza istnieje dwa razy, obie wersje są obok siebie: zostawiasz wybraną, druga znika. Identyczne kopie scalają się same",
                 "When the same diary or calendar entry exists twice after syncing, both versions sit side by side: keep the one you want and drop the other. Identical copies merge on their own"),
            .big("list.bullet.rectangle", "Plany treningowe: tworzysz plan od zera albo z zapisanego treningu, z dniami i docelowymi seriami, i otwierasz go z zakładki Treningi",
                 "Training plans: create a plan from scratch or from a saved workout, with days and target sets, and open it from the Workouts tab"),
            .small("magnifyingglass", "Gdy zbiory ćwiczeń albo ukryte ćwiczenia wyczyszczą listę, wybór ćwiczenia mówi, co ukrywa, zamiast pokazywać pusty ekran",
                   "When your exercise sets or hidden exercises leave the exercise picker empty, it says what it is hiding instead of showing a blank screen"),
            .small("pencil", "Wpisy odżywiania w dzienniku edytujesz w miejscu, a dzienny cel ustawiasz w jednym miejscu",
                   "Nutrition entries in the diary can be edited in place, and the daily goal is set in one place"),
            .small("globe", "Wszystkie teksty interfejsu pochodzą z jednego angielskiego katalogu źródeł, więc polska i angielska wersja idą w parze",
                   "All interface texts now come from a single English source catalogue, so the Polish and English versions stay in step"),
            .small("arrow.triangle.2.circlepath", "Zmiany nazw alternatywnych i ukrycia ćwiczenia zrobione bez połączenia są wysyłane po utworzeniu ćwiczenia, zamiast ginąć po powrocie sieci",
                   "Edits made without a connection to an exercise's alternative names or hidden state are now sent once the exercise itself has been created, instead of being lost when the connection returns"),
        ]),
        ChangelogEntry(version: "0.1.20", date: "2026-12-05", items: [
            .big("house", "Aplikacja otwiera się na zakładce Dziś: kalorie i makro względem celu, kroki, trend wagi, ostatni trening i heatmapa 12 tygodni. Na dole jest przycisk Zacznij trening",
                 "The app opens on the Today tab: calories and macros against your goal, steps, weight trend, last workout and a 12-week heatmap. The Start workout button is at the bottom"),
            .big("heart", "Synchronizacja z Apple Health w obie strony: waga, kalorie, makro, kroki i treningi. Działa automatycznie po otwarciu i w tle",
                 "Two-way Apple Health sync: weight, calories, macros, steps and workouts. It runs automatically when you open the app and in the background"),
            .big("arrow.left.arrow.right", "W Preferencjach wybierzesz, które źródło ma pierwszeństwo: Health, PreWorkout albo Zachowaj oba. Przy Zachowaj oba dzień z różnicą dostaje ikonę konfliktu",
                 "In Preferences you can choose which source wins: Health, PreWorkout or Keep both. With Keep both, a day with different values gets a conflict icon"),
            .small("figure.walk", "Kroki mają wykres godzinowy jak w aplikacji Health, plus widoki tygodnia i miesiąca ze średnią",
                   "Steps have an hourly chart like the Health app, plus week and month views with an average"),
            .small("dumbbell", "Treningi z Health pojawiają się w historii i kalendarzu. Nasze treningi idą do Health z samym czasem, bez kalorii",
                   "Health workouts show up in history and the calendar. Our workouts go to Health with duration only, no calories"),
            .small("play.circle", "Zakładka Na żywo zniknęła z paska. Trening na żywo otwiera się w pierwszej zakładce, a przycisk zmienia się na Wróć do treningu",
                   "The Live tab is gone from the tab bar. A live workout opens in the first tab, and the button changes to Back to workout"),
            .small("square.and.arrow.up", "Udostępnianie kart treningu zostało usunięte",
                   "Workout share cards have been removed"),
        ]),
        ChangelogEntry(version: "0.1.19", date: "2026-12-05", items: [
            .small("checkmark.shield", "Naprawiono podpisywanie archiwum: używa teraz tożsamości Apple Distribution",
                   "Fixed archive signing: pinned to the Apple Distribution identity"),
        ]),
        ChangelogEntry(version: "0.1.18", date: "2026-12-05", items: [
            .small("iphone", "Wysyłka dSYM do Sentry w CI używa teraz Sentry CLI",
                   "Sentry dSYM upload in CI now uses the Sentry CLI"),
        ]),
        ChangelogEntry(version: "0.1.17", date: "2026-12-05", items: [
            .small("house", "Zakładka Dziś: kalorie i makro względem celu, dzisiejsze kroki, 7-dniowy trend wagi, ostatni trening i heatmapa 12 tygodni. Przycisk Zacznij trening otwiera sesję na żywo (Wróć do treningu, gdy trwa)",
                   "Today tab: calories and macros against the daily goal, today's steps, the 7-day weight trend, the last workout, and a 12-week heatmap, with a Start workout button that opens a live session (Back to workout while one is running)"),
            .small("heart", "Rozszerzona dwukierunkowa synchronizacja z Apple Health: odżywianie, kroki i treningi obok wagi, automatycznie po otwarciu aplikacji. Treningi z PreWorkout pojawiają się w Health z samym czasem; treningi z innych aplikacji są w historii i kalendarzu",
                   "Expanded two-way Apple Health sync: nutrition, steps, and workouts sync in both directions alongside weight, automatically after the app opens. PreWorkout workouts appear in Health with duration only; workouts recorded by other apps appear in history and on the calendar"),
            .small("gearshape", "W Ustawieniach › Preferencje wybierasz pierwszeństwo źródła: Health, PreWorkout albo Zachowaj oba. Przy Zachowaj oba dzień z różnicą wagi lub odżywiania ma ikonę konfliktu; przy PreWorkout zastępowane i usuwane są tylko własne wpisy aplikacji w Health",
                   "Data source priority in Settings > Preferences: Health, PreWorkout, or Keep both. With Keep both, a day where weight or nutrition differs shows a conflict icon; with PreWorkout, only PreWorkout's own Health entries are replaced or deleted"),
            .small("figure.walk", "Szczegóły kroków: słupki godzinowe dnia ze średnią z 7 dni oraz słupki dzienne ze średnią tygodnia i miesiąca",
                   "Steps detail views: hourly bars for the day with a 7-day average, and daily bars with an average for week and month"),
            .small("square.and.arrow.up", "Usunięto udostępnianie treningu z podsumowania i dawnych treningów w historii",
                   "Removed workout sharing from the workout summary and from past workouts in history"),
        ]),
        ChangelogEntry(version: "0.1.16", date: "2026-12-03", items: [
            .big("gearshape", "Profil to Twoje dane, cele i konto. Ustawienia dzielą się na Preferencje (trening, język, bateria) i Ogólne (konto, Health, informacje)",
                 "Profile is your data, goals and account. Settings split into Preferences (workout, language, battery) and General (account, Health, about)"),
            .big("flame", "W zakładce Ciało widać kalorie, białko, węglowodany i tłuszcze z dziennika, razem z celem dnia",
                 "The Body tab shows calories, protein, carbs and fat from your diary, along with your daily goal"),
            .small("chart.xyaxis.line", "Na wykresie wagi pomiary z Health są cyjanowymi kropkami, nie krzyżykami",
                   "On the weight chart, Health measurements are cyan dots instead of crosses"),
            .small("pause.circle", "Na pauzie treningu możesz go zakończyć albo porzucić, nie tylko wznowić",
                   "When a live workout is paused, you can finish or discard it, not just resume"),
            .small("chevron.down", "Na podsumowaniu treningu przycisk Zapisz nie chowa się już pod paskiem zakładek",
                   "On the workout summary, the Save button no longer hides under the tab bar"),
        ]),
        ChangelogEntry(version: "0.1.15", date: "2026-12-03", items: [
            .big("battery.100percent", "Oszczędzanie baterii (włączone domyślnie) podczas treningu płynnie gasi gradient tła na czarny ekran",
                 "Battery saver (on by default) fades the background gradient to black during a workout"),
            .big("sun.max", "Możesz zostawić ekran włączony na czas treningu — też włączone domyślnie",
                 "You can keep the screen on during a workout — also on by default"),
            .small("iphone", "Czarny ekran startowy, żeby przy jasnym motywie systemu nie mignęło białe tło",
                   "A black launch screen, so the app no longer flashes white when the system is in light mode"),
        ]),
        ChangelogEntry(version: "0.1.14", date: "2026-12-02", items: [
            .big("scalemass", "Lista i wykres wagi działają znowu jak wcześniej: bez uzupełniania pustych dni i bez zmian w lukach",
                 "The weight list and chart work as they did before: no empty days filled in, and no changes to how gaps are handled"),
        ]),
        ChangelogEntry(version: "0.1.13", date: "2026-12-02", items: [
            .big("stopwatch", "Timer serii i sesji liczy dalej, kiedy przejdziesz do innego ćwiczenia. Na ekranie widać, gdzie leci, i możesz wrócić jednym tapnięciem",
                 "The set and session timer keeps running when you switch exercises. A chip shows where it is running, and a tap takes you back"),
            .big("calendar", "Lista wagi pokazuje każdy dzień od pierwszego wpisu, także puste. Wykres nie łączy już pomiarów przez miesiące bez danych",
                 "The weight list shows every day from your first entry, including empty ones. The chart no longer connects measurements across months without data"),
            .big("arrow.counterclockwise", "Na starcie treningu widać ostatni trening do powtórzenia, listę poprzednich i wybór domyślnej przerwy",
                 "The live start screen shows your last workout to repeat, a list of earlier ones, and a default rest picker"),
            .small("eye.slash", "W szczegółach ćwiczenia możesz je ukryć, żeby nie pojawiało się w wyborze podczas treningu na żywo",
                   "In exercise details you can hide an exercise so it no longer appears in the live workout picker"),
            .small("ellipsis", "W menu treningu „Zakończ” i „Porzuć” są teraz obok siebie, a ustawienia trafiły do osobnej grupy",
                   "In the workout menu, Finish and Discard now sit together, and the settings moved into their own group"),
        ]),
        ChangelogEntry(version: "0.1.12", date: "2026-11-27", items: [
            .small("arrow.clockwise", "Błędy 503 i sieciowe są ponawiane, a surowe komunikaty sterownika bazy nie pokazują się w aplikacji",
                   "503 and network errors are retried, and raw driver messages are no longer shown in the app"),
        ]),
        ChangelogEntry(version: "0.1.11", date: "2026-11-26", items: [
            .small("stopwatch", "Tryb stopera, odliczania i ręczny dla serii na czas",
                   "Stopwatch, countdown, and manual modes for timed sets"),
            .small("iphone", "Naprawiono układ ekranu zakończenia treningu; puste sesje treningowe można teraz zapisać",
                   "Fixed the finish-workout screen layout, and empty workout sessions can be saved"),
            .small("ellipsis", "Naprawiono usterki nawigacji i paska zakładek",
                   "Fixed navigation and tab bar glitches"),
        ]),
        ChangelogEntry(version: "0.1.10", date: "2026-11-26", items: [
            .small("calendar", "Datę urodzenia wybierasz z kalendarza zamiast wpisywać wiek",
                   "Birth date is picked from a date picker instead of typing an age"),
            .small("checklist", "Pola liczbowe są walidowane, a złe zapisane dane nie psują już wartości",
                   "Numeric inputs are validated, and bad stored data is tolerated instead of breaking the affected value"),
            .small("heart.text.square", "Synchronizacja wagi z Health wznawia się po zerwaniu sieci w tle",
                   "Health weight sync resumes after background network drops"),
            .small("rectangle.stack", "Lista wpisów wagi jest paginowana",
                   "The weight entries list is paginated"),
        ]),
        ChangelogEntry(version: "0.1.9", date: "2026-11-26", items: [
            .small("chart.line.uptrend.xyaxis", "Sygnały onboardingu i wyszukiwania ćwiczeń w anonimowej analityce produktu",
                   "Onboarding and exercise-search signals in the anonymous product analytics"),
            .small("eye.slash", "Usunięto hałaśliwe sygnały z analityki produktu",
                   "Removed noisy analytics signals that were dropped from the product analytics"),
        ]),
        ChangelogEntry(version: "0.1.8", date: "2026-11-26", items: [
            .small("iphone", "Raporty awarii w Sentry, z wysyłką dSYM z CI",
                   "Sentry crash reporting, with dSYM upload from CI"),
            .small("chart.line.uptrend.xyaxis", "Anonimowa analityka produktu w TelemetryDeck, oparta na sygnałach funkcji",
                   "Anonymous TelemetryDeck product analytics based on feature signals"),
        ]),
        ChangelogEntry(version: "0.1.7", date: "2026-11-26", items: [
            .big("calendar", "Kalendarz ma teraz własną zakładkę: widok miesiąca i tygodnia, aktywności i notatki do dni",
                 "The calendar has its own tab: month and week views, activities and day notes"),
            .big("icloud.and.arrow.up", "Bez internetu zapiszesz trening, wagę i profil — zmiany wyślą się, gdy wróci sieć",
                 "Save a workout, weight and profile without a connection — changes upload when you're back online"),
            .big("chart.line.uptrend.xyaxis", "Wykres wagi pokazuje zakres wokół Twoich wartości i uśrednia dłuższe okresy, tak jak aplikacja Health",
                 "The weight chart zooms to your values and averages longer ranges, like the Health app"),
            .big("heart.text.square", "Synchronizacja wagi z Health pokazuje postęp, a każdy wpis informuje, czy pochodzi z aplikacji, czy z importu",
                 "Weight sync with Health shows progress, and every entry shows whether it came from the app or from an import"),
            .small("person.crop.circle", "Profil ma jeden styl i grupy. Kliknij kartę u góry, żeby edytować. Waga, BMI i cel dzienny są w nowej zakładce Ciało",
                   "A consistent profile: tap the card at the top to edit. Weight, BMI and the daily goal live in a new Body tab"),
        ]),
        ChangelogEntry(version: "0.1.6", date: "2026-11-26", items: [
            .big("hourglass", "Nowy typ „Sesja”: blok czasu, np. 40 minut handstanda, z licznikiem prób i notatką",
                 "New Session type: a time block, e.g. 40 minutes of handstand, with an attempts counter and a note"),
            .big("timer", "Seria na czas zapisuje się sama po „Stop”, a przerwa startuje od razu",
                 "Timed sets save themselves when you tap Stop, and rest starts right away"),
            .big("clock", "Czas wszędzie jako minuty i sekundy (1:30, 1:05:00), ustawiany wygodnymi kółkami",
                 "Times everywhere as minutes and seconds (1:30, 1:05:00), set with easy wheels"),
            .big("arrow.uturn.backward", "Pominięte ćwiczenie przywrócisz jednym przyciskiem „Przywróć”",
                 "Bring a skipped exercise back with one Restore button"),
            .small("plus.circle", "„Jeszcze seria” dodaje kolejną serię zamiast zaczynać od pierwszej",
                   "\"One more set\" adds the next set instead of starting over from set 1"),
            .small("hand.tap", "Przyciski − / + nie otwierają już okna serii i nie reagują, gdy przesuwasz między ćwiczeniami",
                   "The − / + buttons no longer open the set sheet or fire while you swipe between exercises"),
            .small("rectangle.stack", "Wybór miejsca nowego ćwiczenia w czytelnym arkuszu, potwierdzenia na środku ekranu",
                   "Choosing where to add an exercise is a clear sheet; confirmations sit in the middle of the screen"),
            .small("clock.badge.checkmark", "Zegar treningu po godzinie mieści się w jednej linii, także na Dynamic Island",
                   "The workout clock stays on one line past one hour, also in the Dynamic Island"),
            .small("bolt.horizontal", "Aplikacja otwiera się od razu z danymi na telefonie i odświeża je w tle tylko, gdy coś się zmieniło",
                   "The app opens instantly from data on the phone and refreshes in the background only when something has changed"),
            .small("person.text.rectangle", "Opcjonalne nazwisko w profilu, a poziom aktywności i dane z kalkulatora zapisują się na koncie",
                   "Optional last name in your profile, and the activity level and calculator data are saved to your account"),
            .small("person.badge.key", "Nowy, czytelniejszy ekran logowania, od razu widać, co aplikacja daje",
                   "A clearer sign-in screen that shows what the app is for"),
            .small("calendar", "Kalendarz z zaznaczonymi dniami treningów",
                   "A calendar that marks the days you trained"),
            .small("chart.line.uptrend.xyaxis", "Wykres wagi i synchronizacja z aplikacją Health",
                   "A weight chart and two-way sync with the Health app"),
            .small("sparkles", "Nowy ekran „Co nowego” w Profilu",
                   "New What's new screen in Profile"),
        ]),
        ChangelogEntry(version: "0.1.5", date: "2026-11-26", items: [
            .big("apple.logo", "Logowanie przez Apple i Twoje własne konto",
                 "Sign in with Apple and your own account"),
            .small("person.crop.circle.badge.xmark", "Wylogowanie i usuwanie konta w Ustawieniach",
                   "Sign out and delete your account in Settings"),
        ]),
        ChangelogEntry(version: "0.1.4", date: "2026-11-20", items: [
            .big("link", "Combo z osobną liczbą powtórzeń dla każdego ruchu, np. 1 / 5 / 1",
                 "Combos with separate reps for each movement, e.g. 1 / 5 / 1"),
            .small("target", "Usuwanie celu dziennego działa bez błędu, a cel bez kompletu makro pokazuje samo kcal",
                   "Deleting the daily goal works without an error, and a goal without all macros shows just kcal"),
            .small("questionmark.circle", "Kalkulator mówi, którego pola brakuje",
                   "The calculator tells you which field is missing"),
        ]),
        ChangelogEntry(version: "0.1.3", date: "2026-11-20", items: [
            .small("checkmark.shield", "Aplikacja nie zamyka się już po zapisaniu treningu na żywo",
                   "The app no longer closes after saving a live workout"),
        ]),
        ChangelogEntry(version: "0.1.2", date: "2026-11-20", items: [
            .big("square.stack.3d.up", "Wybierasz, z których zbiorów ćwiczeń korzystasz: Kalistenika, Siłownia, Własne",
                 "Pick which exercise sets you use: Calisthenics, Gym, Your own"),
            .small("flame", "Kalkulator kalorii zaczyna od pustych pól i pamięta dane na telefonie",
                   "The calorie calculator starts empty and remembers your data on the phone"),
            .small("checklist", "Prostszy wybór i wyłączanie planu kalorycznego",
                   "Simpler choosing and turning off of a calorie plan"),
        ]),
        ChangelogEntry(version: "0.1.1", date: "2026-11-20", items: [
            .big("figure.strengthtraining.traditional", "Nowy trening na żywo: duża liczba powtórzeń, jedna główna akcja i jasne „Teraz” oraz „Zrobione”",
                 "New live workout: big rep count, one main action and a clear Now vs Done"),
            .big("play.circle", "Osobna zakładka „Na żywo” z szybkim „Powtórz trening”",
                 "A dedicated Live tab with quick Repeat workout"),
        ]),
        ChangelogEntry(version: "0.1.0", date: "2026-11-19", items: [
            .big("iphone", "Pierwsza wersja na iPhone'a: treningi, ćwiczenia, kalorie i profil",
                 "First iPhone version: workouts, exercises, calories and profile"),
            .big("timer", "Trening na żywo z przerwą, superseriami i Live Activity na ekranie blokady",
                 "Live workouts with rest timer, supersets and a Lock Screen Live Activity"),
            .small("globe", "Polski i angielski; język zmienisz w ustawieniach iOS",
                   "Polish and English; change the language in iOS Settings"),
        ]),
    ]
}

/// "0.1.10" > "0.1.9": compares dot-separated numbers.
enum AppVersion {
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func less(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r }
        }
        return false
    }
}
