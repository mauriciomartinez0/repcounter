// Navigation. One stack per root screen (login, sensor connection, home),
// mirroring the Flutter navigator: pushes, replacements and "back to the
// first screen".

import SwiftUI
import UIKit

/// What a workout starts with. Its id is the workout's in the WorkoutCenter,
/// which creates the controller when the workout starts.
struct WorkoutSpec: Hashable {
    enum Kind: Hashable {
        case routine(Routine)
        case free(Exercise, weightKg: Double?)
    }

    let id = UUID()
    let kind: Kind
    /// Alternatives picked before starting: exercise id by the item's index.
    var choices: [Int: String] = [:]
    /// The trainer's client the workout is recorded for; nil for the user.
    var client: ClientRef? = nil
    /// The same person's workout in progress to end ("Terminarlo y empezar
    /// este") once this one really starts: after connecting the sensor.
    var replaces: UUID? = nil
}

struct PickerRequest: Hashable {
    let id = UUID()
    let title: String
    var single = false
}

enum Route: Hashable {
    case register
    /// Sensor connection opened from a badge or before a workout: it closes
    /// on connect (and opens `then`, when given).
    case connection(then: WorkoutSpec?)
    case settings
    // `client`: whose data the screen shows and changes (see `Route.client`);
    // nil for the user's own.
    case routineDetail(String, client: ClientRef? = nil)
    case routineEditor(Routine?, client: ClientRef? = nil)
    case routineLibrary(client: ClientRef? = nil)
    /// A program of the library, by id.
    case libraryProgram(String, client: ClientRef? = nil)
    /// `options`: the exercise and its alternatives, when it comes from a
    /// routine item that has some.
    case exerciseDetail(Exercise, options: [Exercise] = [], client: ClientRef? = nil)
    case picker(PickerRequest)
    case workout(WorkoutSpec)
    case summary(WorkoutSession, justFinished: Bool, client: ClientRef? = nil)
    /// A session entered by hand, without the sensor.
    case manualSession(client: ClientRef? = nil)
    case progress(Exercise, client: ClientRef? = nil)
    /// Progress of a routine's sessions, by routine id.
    case routineProgress(String, client: ClientRef? = nil)
    case devPanel
    case devCapture(String)
    /// A trainer's client: their routines, history and progress.
    case clientDetail(ClientRef)
    /// A code for a client without the app to claim their data with.
    case clientAccess(ClientRef)
    /// The trainer's invitations: create one, see and revoke the pending.
    case invitations

    /// The trainer's client whose data this screen is about; nil when it is
    /// the user's own. RouteScreen gives the screen that client's repository.
    var client: ClientRef? {
        switch self {
        case .connection(let then): then?.client
        case .workout(let spec): spec.client
        case .routineDetail(_, let client), .routineEditor(_, let client), .exerciseDetail(_, _, let client),
             .summary(_, _, let client), .manualSession(let client), .progress(_, let client),
             .routineProgress(_, let client), .routineLibrary(let client), .libraryProgram(_, let client):
            client
        case .clientDetail(let client), .clientAccess(let client):
            client
        case .register, .settings, .picker, .devPanel, .devCapture, .invitations:
            nil
        }
    }

    /// Shows the way back to the workouts in progress (ActiveWorkoutsPill).
    /// Not on a workout, nor on the screens that are part of starting or
    /// closing one.
    var showsWorkoutsPill: Bool {
        switch self {
        case .workout, .connection, .picker, .register: false
        case .summary(_, let justFinished, _): !justFinished
        default: true
        }
    }

    /// The first screen of a client, which already says who it is.
    var isClientHome: Bool {
        if case .clientDetail = self { return true }
        if case .clientAccess = self { return true }
        return false
    }
}

/// The tabs of the home screen, in the order they show.
enum HomeTab: Hashable, CaseIterable {
    case clients, routines, exercises, history, progress

    var label: String {
        switch self {
        case .clients: "Clientes"
        case .routines: "Rutinas"
        case .exercises: "Ejercicios"
        case .history: "Historial"
        case .progress: "Progreso"
        }
    }

    var icon: AppIconKind {
        switch self {
        case .clients: .people
        case .routines: .list
        case .exercises: .dumbbellFill
        case .history: .history
        case .progress: .trend
        }
    }

    /// The tabs `user` sees.
    static func visible(for user: UserProfile?) -> [HomeTab] {
        // A trainer starts with the clients.
        (user?.isTrainer == true ? [.clients] : []) + [.routines, .exercises, .history, .progress]
    }
}

enum RootScreen { case loading, login, connection, home }

@MainActor
@Observable
final class Router {
    static let shared = Router()

    var root: RootScreen = .loading
    var path: [Route] = []
    /// Selected tab of the home screen.
    var homeTab = HomeTab.routines
    /// The lime counter is on screen: the status bar must be dark on it.
    var limeScreen = false

    /// Routes that cannot be left with the back swipe right now (unsaved
    /// edits, a summary not yet confirmed). Not a workout: leaving it keeps
    /// it running in the background (see WorkoutCenter).
    @ObservationIgnored var blocked: Set<Route> = []
    @ObservationIgnored private var pickerHandlers: [UUID: ([Exercise]) -> Void] = [:]

    var top: Route? { path.last }

    func push(_ route: Route) { path.append(route) }

    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    func replaceTop(with route: Route) {
        if path.isEmpty {
            path = [route]
        } else {
            path[path.count - 1] = route
        }
    }

    /// Back to the first screen of the current root.
    func popToFirst() { path = [] }

    /// Back to the screen of `client` when working on a client's data (the
    /// trainer stays with that client), else to the first screen.
    func popToStart(of client: ClientRef?) {
        if let client, let index = path.firstIndex(of: .clientDetail(client)) {
            path = Array(path.prefix(index + 1))
        } else {
            popToFirst()
        }
    }

    /// Shows the workout of `spec` instead of the current one (chips, after
    /// a summary): the stack is rebuilt under its owner, so no screen of the
    /// previous person stays under another person's workout.
    func switchToWorkout(_ spec: WorkoutSpec) {
        if let client = spec.client {
            path = [.clientDetail(client), .workout(spec)]
        } else {
            path = [.workout(spec)]
            if homeTab == .clients { homeTab = .routines }
        }
    }

    /// Takes the screens of `client` off the stack (their link ended, or
    /// they moved), putting `replacement` where they started. A workout or
    /// a summary not yet confirmed of someone else above them stays, with
    /// whatever covers it: only the client's own screens go then, and
    /// nothing is put in their place.
    func leaveScreens(of client: ClientRef, replacingWith replacement: [Route] = []) {
        guard let first = path.firstIndex(where: { $0.client == client }) else { return }
        let above = path[first...]
        let othersRecording = above.contains { route in
            guard route.client != client else { return false }
            switch route {
            case .workout, .manualSession: return true
            case .summary(_, let justFinished, _): return justFinished
            default: return false
            }
        }
        let kept = othersRecording ? above.filter { $0.client != client } : []
        for route in above where !kept.contains(route) { blocked.remove(route) }
        path = Array(path.prefix(first)) + (othersRecording ? [] : replacement) + kept
    }

    func reset(to root: RootScreen) {
        path = []
        homeTab = .routines
        self.root = root
    }

    /// Opens the exercise picker; `handler` receives the chosen exercises.
    func pickExercises(title: String, single: Bool = false, _ handler: @escaping ([Exercise]) -> Void) {
        let request = PickerRequest(title: title, single: single)
        pickerHandlers[request.id] = handler
        push(.picker(request))
    }

    func finishPicker(_ request: PickerRequest, _ result: [Exercise]) {
        pop()
        pickerHandlers.removeValue(forKey: request.id)?(result)
    }

    var swipeBackAllowed: Bool {
        guard let top else { return false }
        return !blocked.contains(top)
    }
}

/// The navigation bar is hidden everywhere (every screen draws its own
/// header), which also disables the back swipe. This brings it back, except
/// on routes that block it.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1 && MainActor.assumeIsolated { Router.shared.swipeBackAllowed }
    }
}

extension View {
    /// Keeps the back swipe from leaving `route` while `blocked` is true
    /// (Flutter's PopScope with canPop false).
    func blocksBack(_ route: Route?, _ blocked: Bool) -> some View {
        modifier(BlocksBack(route: route, isBlocked: blocked))
    }
}

private struct BlocksBack: ViewModifier {
    let route: Route?
    let isBlocked: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { update(isBlocked) }
            .onChange(of: isBlocked) { _, value in update(value) }
    }

    private func update(_ value: Bool) {
        guard let route else { return }
        if value {
            Router.shared.blocked.insert(route)
        } else {
            Router.shared.blocked.remove(route)
        }
    }
}
