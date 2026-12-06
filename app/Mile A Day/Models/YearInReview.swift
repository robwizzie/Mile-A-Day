import Foundation

/// `GET /users/:userId/year-in-review?year=YYYY` — Year in Miles: one calendar
/// year of the user's own days.
///
/// Every block is optional: the server sends `null` for a block it does not
/// have enough evidence for, and the story simply has no slide for it. Decoded
/// DEFENSIVELY like `WeeklyRecap` (one mis-typed field in a shipped build must
/// not blank the whole year): numbers accept a number or a numeric string, and
/// an unreadable block reads as absent. No timestamps in the contract — dates
/// are `YYYY-MM-DD` strings.
struct YearInReview: Decodable, Equatable {
    var year: Int
    var isComplete: Bool
    var available: Bool
    var firstName: String?
    var memberSince: String?
    var miles: Miles?
    var streak: Streak?
    var calendar: DayCalendar?
    var fastestMile: FastestMile?
    var clock: Clock?
    var medals: Medals?
    var crew: Crew?
    var nudges: Nudges?
    var flamey: Flamey?
    var photos: Photos?
    var buddy: Buddy?
    var map: HeatMap?
    var ghostWins: Int
    var competitionWins: Int
    var ghost: Ghost?
    var weekdays: Weekdays?
    var compete: Compete?
    var friendsRank: FriendsRank?
    var previous: Previous?
    /// Injury mode this year; nil for anyone who never paused.
    var comeback: Comeback?

    enum CodingKeys: String, CodingKey {
        case year, is_complete, available, first_name, member_since, miles, streak, calendar,
             fastest_mile, clock, medals, crew, nudges, flamey, photos, buddy, map, wins, ghost,
             weekdays, compete, friends_rank, previous, comeback
    }
    private enum WinKeys: String, CodingKey { case ghost_wins, competition_wins }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = c.lossyInt(.year) ?? 0
        isComplete = c.lossyBool(.is_complete) ?? false
        available = c.lossyBool(.available) ?? false
        firstName = try? c.decodeIfPresent(String.self, forKey: .first_name)
        memberSince = try? c.decodeIfPresent(String.self, forKey: .member_since)
        miles = try? c.decodeIfPresent(Miles.self, forKey: .miles)
        streak = try? c.decodeIfPresent(Streak.self, forKey: .streak)
        calendar = try? c.decodeIfPresent(DayCalendar.self, forKey: .calendar)
        fastestMile = try? c.decodeIfPresent(FastestMile.self, forKey: .fastest_mile)
        clock = try? c.decodeIfPresent(Clock.self, forKey: .clock)
        medals = try? c.decodeIfPresent(Medals.self, forKey: .medals)
        crew = try? c.decodeIfPresent(Crew.self, forKey: .crew)
        nudges = try? c.decodeIfPresent(Nudges.self, forKey: .nudges)
        flamey = try? c.decodeIfPresent(Flamey.self, forKey: .flamey)
        photos = try? c.decodeIfPresent(Photos.self, forKey: .photos)
        buddy = try? c.decodeIfPresent(Buddy.self, forKey: .buddy)
        map = try? c.decodeIfPresent(HeatMap.self, forKey: .map)
        let w = try? c.nestedContainer(keyedBy: WinKeys.self, forKey: .wins)
        ghostWins = w?.lossyInt(.ghost_wins) ?? 0
        competitionWins = w?.lossyInt(.competition_wins) ?? 0
        ghost = try? c.decodeIfPresent(Ghost.self, forKey: .ghost)
        weekdays = try? c.decodeIfPresent(Weekdays.self, forKey: .weekdays)
        compete = try? c.decodeIfPresent(Compete.self, forKey: .compete)
        friendsRank = try? c.decodeIfPresent(FriendsRank.self, forKey: .friends_rank)
        previous = try? c.decodeIfPresent(Previous.self, forKey: .previous)
        comeback = try? c.decodeIfPresent(Comeback.self, forKey: .comeback)
    }

    // MARK: Blocks

    struct DayMiles: Decodable, Equatable {
        var date: String
        var miles: Double
        /// What the day was made of (all 0 from an older server).
        var workouts: Int
        var durationSeconds: Double
        var ran: Double
        var walked: Double
        enum CodingKeys: String, CodingKey { case date, miles, workouts, duration_seconds, ran, walked }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            miles = c.lossyDouble(.miles) ?? 0
            workouts = c.lossyInt(.workouts) ?? 0
            durationSeconds = c.lossyDouble(.duration_seconds) ?? 0
            ran = c.lossyDouble(.ran) ?? 0
            walked = c.lossyDouble(.walked) ?? 0
        }
    }

    struct DayCount: Decodable, Equatable {
        var date: String
        var count: Int
        enum CodingKeys: String, CodingKey { case date, count }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            count = c.lossyInt(.count) ?? 0
        }
    }

    struct MonthMiles: Decodable, Equatable {
        var month: Int
        var miles: Double
        enum CodingKeys: String, CodingKey { case month, miles }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            month = c.lossyInt(.month) ?? 1
            miles = c.lossyDouble(.miles) ?? 0
        }
    }

    struct Miles: Decodable, Equatable {
        var total: Double
        var ran: Double
        var walked: Double
        var workouts: Int
        var runs: Int
        var walks: Int
        var totalDurationSeconds: Double
        var longestWorkoutMiles: Double
        /// The single longest workout, with its day (nil from an older server).
        var longestWorkout: LongestWorkout?
        var biggestDay: DayMiles?
        var bestMonth: MonthMiles?
        /// The best seven days in a row (nil from an older server).
        var bestWeek: BestWeek?
        var byMonth: [Double]

        enum CodingKeys: String, CodingKey {
            case total, ran, walked, workouts, runs, walks, total_duration_seconds,
                 longest_workout_miles, longest_workout, biggest_day, best_month, best_week, by_month
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lossyDouble(.total) ?? 0
            ran = c.lossyDouble(.ran) ?? 0
            walked = c.lossyDouble(.walked) ?? 0
            workouts = c.lossyInt(.workouts) ?? 0
            runs = c.lossyInt(.runs) ?? 0
            walks = c.lossyInt(.walks) ?? 0
            totalDurationSeconds = c.lossyDouble(.total_duration_seconds) ?? 0
            longestWorkoutMiles = c.lossyDouble(.longest_workout_miles) ?? 0
            longestWorkout = try? c.decodeIfPresent(LongestWorkout.self, forKey: .longest_workout)
            biggestDay = try? c.decodeIfPresent(DayMiles.self, forKey: .biggest_day)
            bestMonth = try? c.decodeIfPresent(MonthMiles.self, forKey: .best_month)
            bestWeek = try? c.decodeIfPresent(BestWeek.self, forKey: .best_week)
            byMonth = (try? c.decodeIfPresent([Double].self, forKey: .by_month)) ?? []
        }
    }

    struct BestWeek: Decodable, Equatable {
        var startDate: String
        var endDate: String
        var miles: Double
        var days: Int
        enum CodingKeys: String, CodingKey { case start_date, end_date, miles, days }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startDate = (try? c.decode(String.self, forKey: .start_date)) ?? ""
            endDate = (try? c.decode(String.self, forKey: .end_date)) ?? ""
            miles = c.lossyDouble(.miles) ?? 0
            days = c.lossyInt(.days) ?? 0
        }
    }

    /// Miles and days out by day of the week, Sunday first.
    struct Weekdays: Decodable, Equatable {
        var miles: [Double]
        var days: [Int]
        var top: Int
        enum CodingKeys: String, CodingKey { case miles, days, top }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            miles = (try? c.decodeIfPresent([Double].self, forKey: .miles)) ?? []
            days = (try? c.decodeIfPresent([Int].self, forKey: .days)) ?? []
            top = min(6, max(0, c.lossyInt(.top) ?? 0))
        }
    }

    /// Whoever the user duelled most, and how it went.
    struct Rival: Decodable, Equatable {
        var person: Person
        var won: Int
        var lost: Int
        var tied: Int
        enum CodingKeys: String, CodingKey { case won, lost, tied }
        init(from decoder: Decoder) throws {
            person = try Person(from: decoder)
            let c = try decoder.container(keyedBy: CodingKeys.self)
            won = c.lossyInt(.won) ?? 0
            lost = c.lossyInt(.lost) ?? 0
            tied = c.lossyInt(.tied) ?? 0
        }
    }

    /// Competitions finished this year and Head-to-Head duels.
    struct Compete: Decodable, Equatable {
        var competitions: Int
        var competitionWins: Int
        var podiums: Int
        var duelsWon: Int
        var duelsLost: Int
        var duelsTied: Int
        var rival: Rival?
        var duels: Int { duelsWon + duelsLost + duelsTied }
        enum CodingKeys: String, CodingKey { case competitions, competition_wins, podiums, duels, rival }
        private enum DuelKeys: String, CodingKey { case won, lost, tied }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            competitions = c.lossyInt(.competitions) ?? 0
            competitionWins = c.lossyInt(.competition_wins) ?? 0
            podiums = c.lossyInt(.podiums) ?? 0
            let d = try? c.nestedContainer(keyedBy: DuelKeys.self, forKey: .duels)
            duelsWon = d?.lossyInt(.won) ?? 0
            duelsLost = d?.lossyInt(.lost) ?? 0
            duelsTied = d?.lossyInt(.tied) ?? 0
            rival = (try? c.decodeIfPresent(Rival.self, forKey: .rival)).flatMap { $0.person.userId.isEmpty ? nil : $0 }
        }
    }

    /// Place by miles among the user and their friends.
    struct FriendsRank: Decodable, Equatable {
        var rank: Int
        var of: Int
        /// The user and their friends in order of miles, each with their place
        /// and (from a server that sends it) their miles for the year. The
        /// server leaves out a friend whose workouts are private and a friend
        /// with no miles, so places can skip. Empty from an older server.
        var friends: [Friend]

        struct Friend: Decodable, Equatable, Identifiable {
            var person: Person
            var rank: Int
            var isMe: Bool
            /// Their miles for the year; nil from a server that sends none.
            var miles: Double?
            var id: String { person.userId }
            enum CodingKeys: String, CodingKey { case rank, is_me, miles }
            init(from decoder: Decoder) throws {
                person = try Person(from: decoder)
                let c = try decoder.container(keyedBy: CodingKeys.self)
                rank = c.lossyInt(.rank) ?? 0
                isMe = c.lossyBool(.is_me) ?? false
                miles = c.lossyDouble(.miles)
            }
        }

        enum CodingKeys: String, CodingKey { case rank, of, friends }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rank = c.lossyInt(.rank) ?? 0
            of = c.lossyInt(.of) ?? 0
            friends = ((try? c.decodeIfPresent([Friend].self, forKey: .friends)) ?? [])
                .filter { !$0.person.userId.isEmpty && $0.rank >= 1 }
        }
    }

    /// Injury mode: the days the streak was paused to heal.
    struct Comeback: Decodable, Equatable {
        var pauses: Int
        var days: Int
        var frozenStreak: Int
        var firstDay: String
        var backOn: String?
        var stillPaused: Bool
        var miles: Double
        var daysMoved: Int
        enum CodingKeys: String, CodingKey {
            case pauses, days, frozen_streak, first_day, back_on, still_paused, miles, days_moved
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pauses = c.lossyInt(.pauses) ?? 0
            days = c.lossyInt(.days) ?? 0
            frozenStreak = c.lossyInt(.frozen_streak) ?? 0
            firstDay = (try? c.decode(String.self, forKey: .first_day)) ?? ""
            backOn = try? c.decodeIfPresent(String.self, forKey: .back_on)
            stillPaused = c.lossyBool(.still_paused) ?? false
            miles = c.lossyDouble(.miles) ?? 0
            daysMoved = c.lossyInt(.days_moved) ?? 0
        }
    }

    /// The year before.
    struct Previous: Decodable, Equatable {
        var year: Int
        var miles: Double
        /// Its miles up to the same day of the year.
        var milesToDate: Double
        var activeDays: Int
        var workouts: Int
        enum CodingKeys: String, CodingKey { case year, miles, miles_to_date, active_days, workouts }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            year = c.lossyInt(.year) ?? 0
            miles = c.lossyDouble(.miles) ?? 0
            milesToDate = c.lossyDouble(.miles_to_date) ?? miles
            activeDays = c.lossyInt(.active_days) ?? 0
            workouts = c.lossyInt(.workouts) ?? 0
        }
    }

    /// Ghost races won this year (only wins are ever recorded).
    struct Ghost: Decodable, Equatable {
        var wins: Int
        var bestMarginSeconds: Double
        var bestDate: String
        var friendWins: Int
        /// The year's finished races, newest first. Empty from an older server.
        var races: [Race]

        struct Race: Decodable, Equatable {
            var date: String
            var workoutType: String
            /// The user's mile and the ghost's.
            var seconds: Double
            var ghostSeconds: Double
            /// Positive = won by.
            var marginSeconds: Double
            var won: Bool
            /// The ghost was a friend's mile; `friend` names them when the
            /// server still may.
            var friendGhost: Bool
            var friend: Person?
            enum CodingKeys: String, CodingKey {
                case date, workout_type, seconds, ghost_seconds, margin_seconds, won, friend_ghost, friend
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                date = (try? c.decode(String.self, forKey: .date)) ?? ""
                workoutType = (try? c.decode(String.self, forKey: .workout_type)) ?? ""
                seconds = c.lossyDouble(.seconds) ?? 0
                ghostSeconds = c.lossyDouble(.ghost_seconds) ?? 0
                marginSeconds = c.lossyDouble(.margin_seconds) ?? 0
                won = c.lossyBool(.won) ?? (marginSeconds > 0)
                friendGhost = c.lossyBool(.friend_ghost) ?? false
                friend = (try? c.decodeIfPresent(Person.self, forKey: .friend)).flatMap { $0.userId.isEmpty ? nil : $0 }
            }
        }

        enum CodingKeys: String, CodingKey { case wins, best_margin_seconds, best_date, friend_wins, races }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            wins = c.lossyInt(.wins) ?? 0
            bestMarginSeconds = c.lossyDouble(.best_margin_seconds) ?? 0
            bestDate = (try? c.decode(String.self, forKey: .best_date)) ?? ""
            friendWins = c.lossyInt(.friend_wins) ?? 0
            races = ((try? c.decodeIfPresent([Race].self, forKey: .races)) ?? [])
                .filter { $0.seconds > 0 && $0.ghostSeconds > 0 }
        }
    }

    struct LongestWorkout: Decodable, Equatable {
        var miles: Double
        var date: String
        var workoutType: String
        var durationSeconds: Double
        var calories: Double
        enum CodingKeys: String, CodingKey { case miles, date, workout_type, duration_seconds, calories }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            miles = c.lossyDouble(.miles) ?? 0
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            workoutType = (try? c.decode(String.self, forKey: .workout_type)) ?? ""
            durationSeconds = c.lossyDouble(.duration_seconds) ?? 0
            calories = c.lossyDouble(.calories) ?? 0
        }
    }

    struct Streak: Decodable, Equatable {
        var days: Int
        var startDate: String
        var endDate: String
        var beganBeforeYear: Bool
        var fullLength: Int
        var isCurrent: Bool
        enum CodingKeys: String, CodingKey {
            case days, start_date, end_date, began_before_year, full_length, is_current
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            days = c.lossyInt(.days) ?? 0
            startDate = (try? c.decode(String.self, forKey: .start_date)) ?? ""
            endDate = (try? c.decode(String.self, forKey: .end_date)) ?? ""
            beganBeforeYear = c.lossyBool(.began_before_year) ?? false
            fullLength = c.lossyInt(.full_length) ?? 0
            isCurrent = c.lossyBool(.is_current) ?? false
        }
    }

    struct DayCalendar: Decodable, Equatable {
        /// One character per day of the year: `1` done, `2` covered by a
        /// token, `0` missed, `.` not yet.
        var days: String
        /// What was done each day, one character per day like `days`: `r`
        /// ran, `w` walked, `b` both, `.` no workout. Empty from a server
        /// that doesn't send it (every done day is then drawn the one way).
        var kinds: String
        var daysInYear: Int
        var daysElapsed: Int
        var activeDays: Int
        var coveredDays: Int
        var streaksSaved: Int
        var tokensUsed: Int
        var assistsGiven: Int
        enum CodingKeys: String, CodingKey {
            case days, kinds, days_in_year, days_elapsed, active_days, covered_days, streaks_saved,
                 tokens_used, assists_given
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            days = (try? c.decode(String.self, forKey: .days)) ?? ""
            kinds = (try? c.decode(String.self, forKey: .kinds)) ?? ""
            daysInYear = c.lossyInt(.days_in_year) ?? 365
            daysElapsed = c.lossyInt(.days_elapsed) ?? daysInYear
            activeDays = c.lossyInt(.active_days) ?? 0
            coveredDays = c.lossyInt(.covered_days) ?? 0
            streaksSaved = c.lossyInt(.streaks_saved) ?? 0
            tokensUsed = c.lossyInt(.tokens_used) ?? 0
            assistsGiven = c.lossyInt(.assists_given) ?? 0
        }
    }

    struct MonthPace: Decodable, Equatable {
        var month: Int
        var paceSeconds: Double
        enum CodingKeys: String, CodingKey { case month, pace_seconds }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            month = c.lossyInt(.month) ?? 1
            paceSeconds = c.lossyDouble(.pace_seconds) ?? 0
        }
    }

    struct FastestMile: Decodable, Equatable {
        var paceSeconds: Double
        var date: String
        var workoutType: String
        var byMonth: [Double?]
        var firstMonth: MonthPace?
        enum CodingKeys: String, CodingKey { case pace_seconds, date, workout_type, by_month, first_month }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            paceSeconds = c.lossyDouble(.pace_seconds) ?? 0
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            workoutType = (try? c.decode(String.self, forKey: .workout_type)) ?? ""
            byMonth = (try? c.decodeIfPresent([Double?].self, forKey: .by_month)) ?? []
            firstMonth = try? c.decodeIfPresent(MonthPace.self, forKey: .first_month)
        }
    }

    struct Clock: Decodable, Equatable {
        /// A plain string, read through `YearPersona(server:)`: a type a newer
        /// server adds must not fail the decode.
        var persona: String
        var hours: [Int]
        var peakHour: Int
        var weekendShare: Double
        var workouts: Int
        enum CodingKeys: String, CodingKey { case persona, hours, peak_hour, weekend_share, workouts }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            persona = (try? c.decode(String.self, forKey: .persona)) ?? ""
            hours = (try? c.decodeIfPresent([Int].self, forKey: .hours)) ?? []
            peakHour = c.lossyInt(.peak_hour) ?? 0
            weekendShare = c.lossyDouble(.weekend_share) ?? 0
            workouts = c.lossyInt(.workouts) ?? 0
        }
    }

    struct Medal: Decodable, Equatable, Identifiable {
        var badgeId: String
        var name: String
        var description: String
        var rarity: String
        var earnedOn: String
        var ownerShare: Double
        var id: String { badgeId }
        enum CodingKeys: String, CodingKey { case badge_id, name, description, rarity, earned_on, owner_share }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            badgeId = (try? c.decode(String.self, forKey: .badge_id)) ?? ""
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            description = (try? c.decode(String.self, forKey: .description)) ?? ""
            rarity = (try? c.decode(String.self, forKey: .rarity)) ?? "common"
            earnedOn = (try? c.decode(String.self, forKey: .earned_on)) ?? ""
            ownerShare = c.lossyDouble(.owner_share) ?? 1
        }
    }

    struct Medals: Decodable, Equatable {
        var earned: Int
        var rarest: [Medal]
        enum CodingKeys: String, CodingKey { case earned, rarest }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            earned = c.lossyInt(.earned) ?? 0
            rarest = ((try? c.decodeIfPresent([Medal].self, forKey: .rarest)) ?? []).filter { !$0.badgeId.isEmpty }
        }
    }

    /// Someone the year names: a friend hyped most, a walking buddy.
    struct Person: Decodable, Equatable, Identifiable {
        var userId: String
        var username: String?
        var firstName: String?
        var profileImageUrl: String?
        var count: Int
        var miles: Double
        var id: String { userId }
        /// What to call them: first name, else @username.
        var displayName: String {
            if let firstName, !firstName.isEmpty { return firstName }
            if let username, !username.isEmpty { return "@\(username)" }
            return String(localized: "A friend")
        }
        enum CodingKeys: String, CodingKey { case user_id, username, first_name, profile_image_url, count, miles }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            userId = (try? c.decode(String.self, forKey: .user_id)) ?? ""
            username = try? c.decodeIfPresent(String.self, forKey: .username)
            firstName = try? c.decodeIfPresent(String.self, forKey: .first_name)
            profileImageUrl = try? c.decodeIfPresent(String.self, forKey: .profile_image_url)
            count = c.lossyInt(.count) ?? 0
            miles = c.lossyDouble(.miles) ?? 0
        }
    }

    struct Crew: Decodable, Equatable {
        var hypesSent: Int
        var hypesReceived: Int
        var topHyped: Person?
        var topFan: Person?
        /// Up to five each, most first. An older server sends neither list:
        /// they then hold just `topHyped` / `topFan`.
        var hyped: [Person]
        var fans: [Person]
        var peopleHyped: Int
        var peopleWhoHyped: Int
        var biggestDay: DayCount?
        var friendsMade: Int
        var broughtIn: Int
        var broughtInAllTime: Int
        enum CodingKeys: String, CodingKey {
            case hypes_sent, hypes_received, top_hyped, top_fan, friends_made, brought_in, brought_in_all_time,
                 hyped, fans, people_hyped, people_who_hyped, biggest_day
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hypesSent = c.lossyInt(.hypes_sent) ?? 0
            hypesReceived = c.lossyInt(.hypes_received) ?? 0
            topHyped = try? c.decodeIfPresent(Person.self, forKey: .top_hyped)
            topFan = try? c.decodeIfPresent(Person.self, forKey: .top_fan)
            let list: (CodingKeys, Person?) -> [Person] = { key, first in
                let rows = ((try? c.decodeIfPresent([Person].self, forKey: key)) ?? []).filter { !$0.userId.isEmpty }
                return rows.isEmpty ? [first].compactMap { $0 } : rows
            }
            hyped = list(.hyped, topHyped)
            fans = list(.fans, topFan)
            peopleHyped = c.lossyInt(.people_hyped) ?? 0
            peopleWhoHyped = c.lossyInt(.people_who_hyped) ?? 0
            biggestDay = try? c.decodeIfPresent(DayCount.self, forKey: .biggest_day)
            friendsMade = c.lossyInt(.friends_made) ?? 0
            broughtIn = c.lossyInt(.brought_in) ?? 0
            broughtInAllTime = c.lossyInt(.brought_in_all_time) ?? 0
        }
    }

    struct Nudges: Decodable, Equatable {
        var sent: Int
        var received: Int
        var landed: Int
        var topNudged: Person?
        /// Up to five each, most first: who the user nudged, and who nudged
        /// them. An older server sends neither: the first then holds just
        /// `topNudged`, the second is empty.
        var topNudgedList: [Person]
        var topNudgers: [Person]
        enum CodingKeys: String, CodingKey { case sent, received, landed, top_nudged, top_nudged_list, top_nudgers }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sent = c.lossyInt(.sent) ?? 0
            received = c.lossyInt(.received) ?? 0
            landed = c.lossyInt(.landed) ?? 0
            topNudged = try? c.decodeIfPresent(Person.self, forKey: .top_nudged)
            let list: (CodingKeys) -> [Person] = { key in
                ((try? c.decodeIfPresent([Person].self, forKey: key)) ?? []).filter { !$0.userId.isEmpty && $0.count > 0 }
            }
            let nudged = list(.top_nudged_list)
            topNudgedList = nudged.isEmpty ? [topNudged].compactMap { $0 } : nudged
            topNudgers = list(.top_nudgers)
        }
    }

    /// Flamey's year. His look is NOT read from here: the app draws the look
    /// it already holds (`FlameyFacts.look`), the same one the dashboard wears.
    struct Flamey: Decodable, Equatable {
        var name: String?
        var closetItems: Int
        var unlockedThisYear: Int
        var savedOutfits: Int
        var outfitChanges: Int
        var nameChanges: Int
        enum CodingKeys: String, CodingKey {
            case name, closet_items, unlocked_this_year, saved_outfits, outfit_changes, name_changes
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            closetItems = c.lossyInt(.closet_items) ?? 0
            unlockedThisYear = c.lossyInt(.unlocked_this_year) ?? 0
            savedOutfits = c.lossyInt(.saved_outfits) ?? 0
            outfitChanges = c.lossyInt(.outfit_changes) ?? 0
            nameChanges = c.lossyInt(.name_changes) ?? 0
        }
    }

    struct Photo: Decodable, Equatable, Identifiable {
        var postId: String
        var mediaUrl: String
        var date: String
        var hypes: Int
        var id: String { postId }
        enum CodingKeys: String, CodingKey { case post_id, media_url, date, hypes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            postId = (try? c.decode(String.self, forKey: .post_id)) ?? ""
            mediaUrl = (try? c.decode(String.self, forKey: .media_url)) ?? ""
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            hypes = c.lossyInt(.hypes) ?? 0
        }
    }

    struct Photos: Decodable, Equatable {
        var count: Int
        var top: [Photo]
        enum CodingKeys: String, CodingKey { case count, top }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = c.lossyInt(.count) ?? 0
            top = ((try? c.decodeIfPresent([Photo].self, forKey: .top)) ?? []).filter { !$0.mediaUrl.isEmpty }
        }
    }

    struct Buddy: Decodable, Equatable {
        var total: Int
        var walks: Int
        var runs: Int
        var milesTogether: Double
        var top: [Person]
        enum CodingKeys: String, CodingKey { case total, walks, runs, miles_together, top }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lossyInt(.total) ?? 0
            walks = c.lossyInt(.walks) ?? 0
            runs = c.lossyInt(.runs) ?? 0
            milesTogether = c.lossyDouble(.miles_together) ?? 0
            top = (try? c.decodeIfPresent([Person].self, forKey: .top)) ?? []
        }
    }

    struct HeatMap: Decodable, Equatable {
        /// `[lat, lng, heat 0–1]`, hottest first.
        var cells: [[Double]]
        var minLat: Double
        var maxLat: Double
        var minLng: Double
        var maxLng: Double
        var routes: Int
        var places: Int
        /// Aligned with `cells`: the share of each cell's workouts that were
        /// runs. Empty from an older server (every dot then draws as a run).
        var runShare: [Double]
        var runRoutes: Int
        var walkRoutes: Int
        /// The window a map should open on (falls back to the bounds).
        var focusMinLat: Double
        var focusMaxLat: Double
        var focusMinLng: Double
        var focusMaxLng: Double
        enum CodingKeys: String, CodingKey {
            case cells, bounds, routes, places, run_share, run_routes, walk_routes, focus
        }
        private enum BoundKeys: String, CodingKey { case min_lat, max_lat, min_lng, max_lng }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            cells = ((try? c.decodeIfPresent([[Double]].self, forKey: .cells)) ?? []).filter { $0.count >= 3 }
            let b = try? c.nestedContainer(keyedBy: BoundKeys.self, forKey: .bounds)
            minLat = b?.lossyDouble(.min_lat) ?? 0
            maxLat = b?.lossyDouble(.max_lat) ?? 0
            minLng = b?.lossyDouble(.min_lng) ?? 0
            maxLng = b?.lossyDouble(.max_lng) ?? 0
            routes = c.lossyInt(.routes) ?? 0
            places = c.lossyInt(.places) ?? 1
            runShare = (try? c.decodeIfPresent([Double].self, forKey: .run_share)) ?? []
            runRoutes = c.lossyInt(.run_routes) ?? 0
            walkRoutes = c.lossyInt(.walk_routes) ?? 0
            let f = try? c.nestedContainer(keyedBy: BoundKeys.self, forKey: .focus)
            focusMinLat = f?.lossyDouble(.min_lat) ?? minLat
            focusMaxLat = f?.lossyDouble(.max_lat) ?? maxLat
            focusMinLng = f?.lossyDouble(.min_lng) ?? minLng
            focusMaxLng = f?.lossyDouble(.max_lng) ?? maxLng
        }
    }
}

/// `GET /users/:userId/year-in-review/years` — the years with a review.
struct YearInReviewYears: Decodable, Equatable {
    struct Entry: Decodable, Equatable, Identifiable {
        var year: Int
        var miles: Double
        var activeDays: Int
        var isComplete: Bool
        var id: Int { year }
        enum CodingKeys: String, CodingKey { case year, miles, active_days, is_complete }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            year = c.lossyInt(.year) ?? 0
            miles = c.lossyDouble(.miles) ?? 0
            activeDays = c.lossyInt(.active_days) ?? 0
            isComplete = c.lossyBool(.is_complete) ?? false
        }
    }

    var years: [Entry]
    /// The year whose review is new right now (January only).
    var featuredYear: Int?

    enum CodingKeys: String, CodingKey { case years, featured_year }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        years = ((try? c.decodeIfPresent([Entry].self, forKey: .years)) ?? []).filter { $0.year > 0 }
        featuredYear = c.lossyInt(.featured_year)
    }
}

/// The type a year of start times makes. Every one is a compliment; an
/// unknown value from a newer server reads as the Wildcard.
enum YearPersona: String, CaseIterable {
    case earlyBird = "early_bird"
    case lunchBreaker = "lunch_breaker"
    case goldenHour = "golden_hour"
    case nightOwl = "night_owl"
    case weekendWarrior = "weekend_warrior"
    case wildcard

    init(server: String) { self = YearPersona(rawValue: server) ?? .wildcard }

    var title: String {
        switch self {
        case .earlyBird: return String(localized: "Early Bird")
        case .lunchBreaker: return String(localized: "Lunch Breaker")
        case .goldenHour: return String(localized: "Golden Hour")
        case .nightOwl: return String(localized: "Night Owl")
        case .weekendWarrior: return String(localized: "Weekend Warrior")
        case .wildcard: return String(localized: "Wildcard")
        }
    }

    var line: String {
        switch self {
        case .earlyBird: return String(localized: "Done before most people find their shoes.")
        case .lunchBreaker: return String(localized: "The middle of the day is yours.")
        case .goldenHour: return String(localized: "You like your miles with a sunset.")
        case .nightOwl: return String(localized: "The streetlights know your route.")
        case .weekendWarrior: return String(localized: "Saturdays and Sundays never stood a chance.")
        case .wildcard: return String(localized: "Any hour. No pattern. Still showed up.")
        }
    }

    var symbol: String {
        switch self {
        case .earlyBird: return "sunrise.fill"
        case .lunchBreaker: return "sun.max.fill"
        case .goldenHour: return "sunset.fill"
        case .nightOwl: return "moon.stars.fill"
        case .weekendWarrior: return "calendar"
        case .wildcard: return "dice.fill"
        }
    }
}
