import AppKit
import Combine
import AppAuth
import MurmurCore

struct GoogleCalendarChoice: Decodable, Identifiable {
    let calendarID: String
    var accountID = ""
    var id: String { accountID + "|" + calendarID }
    enum CodingKeys: String, CodingKey { case calendarID = "id", summary, primary, selected, accessRole }
    let summary: String?
    let primary: Bool?
    let selected: Bool?
    let accessRole: String?
    var title: String { summary ?? calendarID }
}

@MainActor final class MeetingCalendar: NSObject, ObservableObject {
    @Published private(set) var events: [ScheduledMeeting] = []
    @Published private(set) var calendars: [GoogleCalendarChoice] = []
    @Published private(set) var connected = false
    @Published private(set) var signingIn = false
    @Published private(set) var refreshing = false
    @Published var message = ""
    @Published var accountLabel = "Google Calendar"
    @Published var clientID = UserDefaults.standard.string(forKey: "googleCalendar.clientID") ?? ""
    @Published var clientSecret = ""
    @Published private(set) var selectedCalendarIDs = Set(UserDefaults.standard.stringArray(forKey: "googleCalendar.selection") ?? [])
    struct Account: Identifiable { let id: String; let label: String }
    private struct SavedAccount: Codable { let id: String; let label: String; let auth: Data }
    @Published private(set) var connectedAccounts: [Account] = []
    private var states: [String: OIDAuthState] = [:]
    private var labels: [String: String] = [:]
    private var redirect: OIDRedirectHTTPHandler?
    private var flow: OIDExternalUserAgentSession?
    private var signInTimeout: Task<Void, Never>?
    private var timer: AnyCancellable?
    private var generation = UUID()
    private let transport = GoogleCalendarTransport()
    var configured: Bool { clientID.hasSuffix(".apps.googleusercontent.com") && !clientID.contains(where: \.isWhitespace) }
    var suggested: ScheduledMeeting? {
        let current = events.filter { $0.isCurrent(at: Date()) }
        if current.count == 1 { return current[0] }
        guard current.isEmpty else { return nil }
        let soon = events.filter { $0.isStartingSoon(at: Date()) }
        return soon.count == 1 ? soon[0] : nil
    }
    override init() {
        super.init()
        do {
            if let data = CalendarKeychain.read("accounts") {
                for saved in try JSONDecoder().decode([SavedAccount].self, from: data) {
                    if let state = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: saved.auth), state.isAuthorized {
                        states[saved.id] = state; labels[saved.id] = saved.label
                    }
                }
            } else if let data = CalendarKeychain.read("authState"),
                      let state = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: data), state.isAuthorized {
                states["legacy"] = state; labels["legacy"] = "Google Calendar"
                selectedCalendarIDs = Set(selectedCalendarIDs.map { "legacy|" + $0 })
                if UserDefaults.standard.bool(forKey: "googleCalendar.didChoose") {
                    UserDefaults.standard.set(true, forKey: "googleCalendar.didChoose.legacy")
                }
                try persist()
                UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
                CalendarKeychain.remove("authState")
            }
            publishAccounts()
        } catch { message = "Reconnect Google Calendar to restore meeting detection." }
        if let data = CalendarKeychain.read("clientSecret") { clientSecret = String(data: data, encoding: .utf8) ?? "" }
        timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect().sink { [weak self] _ in Task { await self?.refresh() } }
        Task { await refresh() }
    }
    func connect() {
        guard !signingIn else { return }
        clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard configured else { message = "Add Murmur’s Google Desktop OAuth client ID in Google app setup first."; return }
        do {
            UserDefaults.standard.set(clientID, forKey: "googleCalendar.clientID")
            if clientSecret.isEmpty { CalendarKeychain.remove("clientSecret") }
            else { try CalendarKeychain.save(Data(clientSecret.utf8), account: "clientSecret") }
            let handler = OIDRedirectHTTPHandler(successURL: nil)
            var listenerError: NSError?
            let redirectURL = handler.startHTTPListener(&listenerError)
            if let listenerError { throw listenerError }
            let config = OIDServiceConfiguration(authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!, tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!)
            let request = OIDAuthorizationRequest(configuration: config, clientId: clientID,
                clientSecret: clientSecret.isEmpty ? nil : clientSecret,
                scopes: ["https://www.googleapis.com/auth/calendar.events.readonly", "https://www.googleapis.com/auth/calendar.calendarlist.readonly"],
                redirectURL: redirectURL, responseType: OIDResponseTypeCode,
                additionalParameters: ["access_type": "offline", "prompt": "consent select_account"])
            generation = UUID(); let attempt = generation
            signingIn = true; message = "Finish signing in and approving calendar access in your browser."
            redirect = handler
            flow = OIDAuthState.authState(byPresenting: request) { [weak self] authState, error in
                Task { @MainActor in
                    guard let self, self.generation == attempt else { return }
                    self.signInTimeout?.cancel(); self.flow = nil; self.redirect = nil
                    defer { if self.generation == attempt { self.signingIn = false } }
                    if let authState {
                        do {
                            let token = try await self.accessToken(for: authState, snapshot: attempt)
                            let choices = try await self.fetchCalendars(token: token)
                            guard self.generation == attempt else { return }
                            guard let label = choices.first(where: { $0.primary == true })?.calendarID else {
                                throw DictationError.message("Google did not return your primary calendar. Approve both calendar permissions and try again.")
                            }
                            let id = self.labels.first(where: { $0.value == label })?.key ?? UUID().uuidString
                            let previousState = self.states[id], previousLabel = self.labels[id]
                            self.states[id] = authState; self.labels[id] = label
                            do { try self.persist() }
                            catch {
                                self.states[id] = previousState; self.labels[id] = previousLabel
                                throw error
                            }
                            self.signingIn = false; self.generation = UUID()
                            self.publishAccounts(); self.message = ""
                            await self.refresh()
                        } catch { if self.generation == attempt { self.message = error.localizedDescription } }
                    } else { self.message = error?.localizedDescription ?? "Google sign-in was cancelled." }
                }
            }
            handler.currentAuthorizationFlow = flow
            signInTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                guard !Task.isCancelled else { return }
                self?.cancelSignIn(); self?.message = "Sign-in timed out. Try again when you’re ready."
            }
        } catch { signingIn = false; message = "Could not start Google sign-in: \(error.localizedDescription)" }
    }
    func cancelSignIn() {
        generation = UUID(); signInTimeout?.cancel(); flow?.cancel(); redirect?.cancelHTTPListener()
        flow = nil; redirect = nil; signingIn = false; message = ""
    }
    func disconnect(_ accountID: String) {
        cancelSignIn()
        let previousState = states.removeValue(forKey: accountID), previousLabel = labels.removeValue(forKey: accountID)
        do { try persist() }
        catch {
            states[accountID] = previousState; labels[accountID] = previousLabel
            message = error.localizedDescription; return
        }
        selectedCalendarIDs = selectedCalendarIDs.filter { !$0.hasPrefix(accountID + "|") }
        UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
        UserDefaults.standard.removeObject(forKey: "googleCalendar.didChoose." + accountID)
        calendars.removeAll { $0.accountID == accountID }; events = []; publishAccounts()
        Task { await refresh() }
        message = "Disconnected on this Mac. You can also remove Murmur from your Google account’s connected apps."
    }
    private func publishAccounts() {
        connectedAccounts = states.keys.map { Account(id: $0, label: labels[$0] ?? "Google Calendar") }.sorted { $0.label < $1.label }
        connected = !states.isEmpty
        accountLabel = connectedAccounts.map(\.label).joined(separator: ", ")
    }
    func setSelected(_ id: String, enabled: Bool) {
        if enabled { selectedCalendarIDs.insert(id) } else { selectedCalendarIDs.remove(id) }
        UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
        if let choice = calendars.first(where: { $0.id == id }) {
            UserDefaults.standard.set(true, forKey: "googleCalendar.didChoose." + choice.accountID)
        }
        generation = UUID(); events = []; Task { await refresh() }
    }
    private func persist() throws {
        let saved = try states.map { id, state in
            SavedAccount(id: id, label: labels[id] ?? "Google Calendar",
                auth: try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true))
        }
        try CalendarKeychain.save(JSONEncoder().encode(saved), account: "accounts")
    }
    private func accessToken(for state: OIDAuthState, snapshot: UUID) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            state.performAction { [weak self] token, _, error in
                Task { @MainActor in
                    guard let self, self.generation == snapshot else {
                        continuation.resume(throwing: CancellationError()); return
                    }
                    if let token {
                        do { try self.persist(); continuation.resume(returning: token) }
                        catch { continuation.resume(throwing: error) }
                    } else { continuation.resume(throwing: error ?? DictationError.message("Google access expired. Reconnect your calendar.")) }
                }
            }
        }
    }
    private func fetchCalendars(token: String) async throws -> [GoogleCalendarChoice] {
        struct CalendarPage: Decodable { let items: [GoogleCalendarChoice]?; let nextPageToken: String? }
        var choices: [GoogleCalendarChoice] = [], page: String?
        repeat {
            var query = [URLQueryItem(name: "maxResults", value: "250")]
            if let page { query.append(URLQueryItem(name: "pageToken", value: page)) }
            let response: CalendarPage = try await transport.get(path: "/calendar/v3/users/me/calendarList", query: query, token: token)
            choices += response.items ?? []; page = response.nextPageToken
        } while page != nil
        return choices.filter { $0.accessRole != "freeBusyReader" }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    func refresh() async {
        guard connected, !refreshing else { return }
        let snapshot = generation
        refreshing = true
        defer {
            refreshing = false
            if generation != snapshot, connected { Task { await refresh() } }
        }
        var allCalendars: [GoogleCalendarChoice] = [], upcoming: [ScheduledMeeting] = [], failures: [String] = []
        let formatter = ISO8601DateFormatter(), now = Date()
        struct EventPage: Decodable { let items: [GoogleCalendarEvent]?; let nextPageToken: String? }
        for account in connectedAccounts {
            guard let state = states[account.id] else { continue }
            do {
                let token = try await accessToken(for: state, snapshot: snapshot)
                var choices = try await fetchCalendars(token: token)
                guard generation == snapshot else { return }
                for index in choices.indices { choices[index].accountID = account.id }
                labels[account.id] = choices.first(where: { $0.primary == true })?.calendarID ?? account.label
                allCalendars += choices
                let preference = "googleCalendar.didChoose." + account.id
                if !UserDefaults.standard.bool(forKey: preference) {
                    selectedCalendarIDs.formUnion(choices.filter { $0.selected == true || $0.primary == true }.map(\.id))
                    UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
                    UserDefaults.standard.set(true, forKey: preference)
                }
                for calendar in choices where selectedCalendarIDs.contains(calendar.id) {
                    var page: String?
                    repeat {
                        var query = [URLQueryItem(name: "timeMin", value: formatter.string(from: now)), URLQueryItem(name: "timeMax", value: formatter.string(from: now.addingTimeInterval(86400))),
                            URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "orderBy", value: "startTime"),
                            URLQueryItem(name: "maxResults", value: "2500"), URLQueryItem(name: "maxAttendees", value: "1")]
                        if let page { query.append(URLQueryItem(name: "pageToken", value: page)) }
                        let encodedID = calendar.calendarID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                        let response: EventPage = try await transport.get(path: "/calendar/v3/calendars/\(encodedID)/events", query: query, token: token)
                        guard generation == snapshot else { return }
                        upcoming += (response.items ?? []).compactMap { $0.scheduled(calendarID: calendar.calendarID, calendarName: calendar.title, now: now) }
                        page = response.nextPageToken
                    } while page != nil
                }
            } catch {
                guard generation == snapshot else { return }
                failures.append("\(account.label): \(error.localizedDescription)")
            }
        }
        guard generation == snapshot else { return }
        calendars = allCalendars; publishAccounts()
        do { try persist() } catch { failures.append(error.localizedDescription) }
        events = Dictionary(grouping: upcoming, by: \.id).values.compactMap(\.first).sorted { $0.start < $1.start }
        message = failures.isEmpty ? "" : "Could not sync " + failures.joined(separator: "\n")

    }
}

private final class GoogleCalendarTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func get<T: Decodable>(path: String, query: [URLQueryItem], token: String) async throws -> T {
        var components = URLComponents(); components.scheme = "https"; components.host = "www.googleapis.com"
        components.percentEncodedPath = path; components.queryItems = query
        guard let url = components.url else { throw DictationError.message("Invalid Google Calendar request.") }
        var request = URLRequest(url: url); request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw DictationError.message("Google Calendar did not respond.") }
        guard response.statusCode == 200 else {
            if response.statusCode == 401 { throw DictationError.message("Sign in to Google again.") }
            if response.statusCode == 403 { throw DictationError.message("Enable Google Calendar API for the OAuth project and approve calendar access.") }
            throw DictationError.message("Google Calendar returned status \(response.statusCode). Try refreshing.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
