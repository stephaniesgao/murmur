import AppKit
import Combine
import AppAuth
import MurmurCore

struct GoogleCalendarChoice: Decodable, Identifiable {
    let id: String
    let summary: String?
    let primary: Bool?
    let selected: Bool?
    let accessRole: String?
    var title: String { summary ?? id }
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
    private var state: OIDAuthState?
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
        if let data = CalendarKeychain.read("authState") {
            do { state = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: data); connected = state?.isAuthorized == true }
            catch { message = "Reconnect Google Calendar to restore meeting detection." }
        }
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
                    self.signInTimeout?.cancel(); self.flow = nil; self.redirect = nil; self.signingIn = false
                    if let authState {
                        do {
                            try self.persist(authState); self.state = authState; self.connected = true; self.message = ""
                            UserDefaults.standard.removeObject(forKey: "googleCalendar.didChoose")
                            await self.refresh()
                        } catch { self.message = error.localizedDescription }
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
    func disconnect() {
        cancelSignIn(); state = nil; connected = false; events = []; calendars = []
        CalendarKeychain.remove("authState")
        message = "Disconnected on this Mac. You can also remove Murmur from your Google account’s connected apps."
    }
    func setSelected(_ id: String, enabled: Bool) {
        if enabled { selectedCalendarIDs.insert(id) } else { selectedCalendarIDs.remove(id) }
        UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
        UserDefaults.standard.set(true, forKey: "googleCalendar.didChoose")
        generation = UUID(); events = []; Task { await refresh() }
    }
    private func persist(_ state: OIDAuthState) throws {
        try CalendarKeychain.save(NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true), account: "authState")
    }
    private func accessToken() async throws -> String {
        guard let state else { throw DictationError.message("Connect Google Calendar first.") }
        let snapshot = generation
        return try await withCheckedThrowingContinuation { continuation in
            state.performAction { [weak self] token, _, error in
                Task { @MainActor in
                    guard let self, self.generation == snapshot, self.state === state else {
                        continuation.resume(throwing: CancellationError()); return
                    }
                    if let token {
                        do { try self.persist(state); continuation.resume(returning: token) }
                        catch { continuation.resume(throwing: error) }
                    } else { continuation.resume(throwing: error ?? DictationError.message("Google access expired. Reconnect your calendar.")) }
                }
            }
        }
    }
    func refresh() async {
        guard connected, !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        let snapshot = generation
        do {
            let token = try await accessToken()
            struct CalendarPage: Decodable { let items: [GoogleCalendarChoice]?; let nextPageToken: String? }
            var choices: [GoogleCalendarChoice] = [], page: String?
            repeat {
                var query = [URLQueryItem(name: "maxResults", value: "250")]
                if let page { query.append(URLQueryItem(name: "pageToken", value: page)) }
                let response: CalendarPage = try await transport.get(path: "/calendar/v3/users/me/calendarList", query: query, token: token)
                choices += response.items ?? []; page = response.nextPageToken
            } while page != nil
            guard generation == snapshot, connected else { return }
            calendars = choices.filter { $0.accessRole != "freeBusyReader" }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            accountLabel = calendars.first(where: { $0.primary == true })?.id ?? "Google Calendar"
            if !UserDefaults.standard.bool(forKey: "googleCalendar.didChoose") {
                selectedCalendarIDs = Set(calendars.filter { $0.selected == true || $0.primary == true }.map(\.id))
                UserDefaults.standard.set(Array(selectedCalendarIDs), forKey: "googleCalendar.selection")
                UserDefaults.standard.set(true, forKey: "googleCalendar.didChoose")
            }
            let formatter = ISO8601DateFormatter(), now = Date()
            struct EventPage: Decodable { let items: [GoogleCalendarEvent]?; let nextPageToken: String? }
            var upcoming: [ScheduledMeeting] = []
            for calendar in calendars where selectedCalendarIDs.contains(calendar.id) {
                page = nil
                repeat {
                    var query = [URLQueryItem(name: "timeMin", value: formatter.string(from: now)), URLQueryItem(name: "timeMax", value: formatter.string(from: now.addingTimeInterval(86400))),
                        URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "orderBy", value: "startTime"),
                        URLQueryItem(name: "maxResults", value: "2500"), URLQueryItem(name: "maxAttendees", value: "1")]
                    if let page { query.append(URLQueryItem(name: "pageToken", value: page)) }
                    let encodedID = calendar.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                    let response: EventPage = try await transport.get(path: "/calendar/v3/calendars/\(encodedID)/events", query: query, token: token)
                    upcoming += (response.items ?? []).compactMap { $0.scheduled(calendarID: calendar.id, calendarName: calendar.title, now: now) }
                    page = response.nextPageToken
                } while page != nil
            }
            guard generation == snapshot, connected else { return }
            events = Dictionary(grouping: upcoming, by: \.id).values.compactMap(\.first).sorted { $0.start < $1.start }; message = ""
        } catch {
            guard generation == snapshot else { return }
            events = []; message = "Could not sync Google Calendar: \(error.localizedDescription)"
        }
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
