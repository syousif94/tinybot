//
//  NLNavigator.swift
//  RoboCar
//

import Foundation
import FoundationModels
import ARKit
import CoreImage
import UIKit

// MARK: - Navigation Tools

/// Saves a discovered object/place to the shared landmark store.
struct StoreLandmarkTool: Tool {
    var generation: UUID
    let name = "storeLandmark"
    let description = "Save a named object or place at its world coordinates so it can be navigated to later by name (e.g. 'fridge', 'couch', 'front door')."

    @Generable
    struct Arguments {
        @Guide(description: "Name of the object or place (e.g. 'fridge', 'couch', 'front door')")
        var name: String

        @Guide(description: "World X coordinate of the object in meters")
        var x: Double

        @Guide(description: "World Y coordinate of the object in meters")
        var y: Double
    }

    func call(arguments: Arguments) async throws -> String {
        try await MainActor.run {
            try NLNavigator.shared.storeLandmark(name: arguments.name, x: arguments.x, y: arguments.y, generation: generation)
        }
    }
}

/// Moves the robot toward a world coordinate chosen by the model.
struct NavigateToGridPointTool: Tool {
    var generation: UUID
    let name = "navigateToGridPoint"
    let description = "Navigate the robot toward a target world coordinate. Choose a point 1–3 meters ahead in the direction of the goal."

    @Generable
    struct Arguments {
        @Guide(description: "World X coordinate to navigate toward, in meters from the AR origin")
        var x: Double

        @Guide(description: "World Y coordinate to navigate toward, in meters from the AR origin")
        var y: Double

        @Guide(description: "Brief explanation of why this point was chosen and what you see in the camera")
        var reason: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await MainActor.run {
            try NLNavigator.shared.navigate(x: arguments.x, y: arguments.y, reason: arguments.reason, generation: generation)
        }
    }
}

/// Called by the model when it believes the robot has reached the destination.
struct DeclareArrivedTool: Tool {
    var generation: UUID
    let name = "declareArrived"
    let description = "Declare that the robot has arrived at the destination. Only call this when the camera view confirms you are at the goal location."

    @Generable
    struct Arguments {
        @Guide(description: "Brief statement confirming what you see that indicates arrival")
        var message: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await MainActor.run {
            try NLNavigator.shared.declareArrived(message: arguments.message, generation: generation)
        }
    }
}

// MARK: - NL Navigator

/// Runs a vision-guided navigation loop on the robot side.
/// Receives a natural language goal from the remote controller, then iteratively
/// prompts the on-device model with the current camera image and grid context
/// to plan and execute navigation steps until arrival or user stop.
@MainActor
final class NLNavigator {

    static let shared = NLNavigator()

    // Set by LiDARViewController at startup
    weak var occupancyGrid: OccupancyGrid?
    weak var arSession: ARSession?

    /// Called with progress/status text for display. nil means hide the status.
    var onStatusChanged: ((String?) -> Void)?

    private(set) var isRunning = false

    /// Set to true by DeclareArrivedTool during a respond() call
    var arrivalDeclared = false

    private var navigationTask: Task<Void, Never>?
    private var generation = UUID()
    private var commandID: UUID?
    private var onEvent: ((String, String) -> Void)?
    private let ciContext = CIContext()

    private init() {}

    // MARK: - Public API

    /// `access` is the cloud model the controller chose for this command; nil runs the on-device model.
    func start(command: String, commandID: UUID? = nil, access: AIModelAccess? = nil, onEvent: ((String, String) -> Void)? = nil) {
        stop(reason: "Superseded by a new command.")
        generation = UUID()
        let run = generation
        self.commandID = commandID
        self.onEvent = onEvent
        isRunning = true
        arrivalDeclared = false
        onStatusChanged?("NL nav: \"\(command)\"")
        onEvent?("accepted", access.map { "Command accepted. Using \($0.label)." } ?? "Command accepted.")
        navigationTask = Task { [weak self] in
            await self?.runLoop(goal: command, generation: run, access: access)
        }
    }

    func accepts(_ generation: UUID) -> Bool {
        isRunning && self.generation == generation && !Task.isCancelled
    }

    func stop(commandID: UUID? = nil, reason: String = "Navigation stopped.") {
        if let commandID, self.commandID != commandID { return }
        generation = UUID()
        navigationTask?.cancel()
        navigationTask = nil
        if isRunning { onEvent?("stopped", reason) }
        onEvent = nil
        self.commandID = nil
        isRunning = false
        arrivalDeclared = false
        PathNavigator.shared.stopNavigation()
        onStatusChanged?(nil)
    }

    // MARK: - Tool Actions

    /// What the three navigation tools do, for the on-device model's tools and for cloud models' tool calls.
    func storeLandmark(name: String, x: Double, y: Double, generation: UUID) throws -> String {
        guard accepts(generation) else { throw CancellationError() }
        SceneLandmarkStore.shared.add(name: name, x: Float(x), y: Float(y))
        return "Stored '\(name)' at (\(String(format: "%.1f", x)), \(String(format: "%.1f", y)))."
    }

    func navigate(x: Double, y: Double, reason: String, generation: UUID) throws -> String {
        guard accepts(generation) else { throw CancellationError() }
        NotificationCenter.default.post(name: .serverSetNavTarget, object: nil, userInfo: ["x": Float(x), "y": Float(y)])
        return "Navigating to (\(String(format: "%.2f", x)), \(String(format: "%.2f", y))): \(reason)"
    }

    func declareArrived(message: String, generation: UUID) throws -> String {
        guard accepts(generation) else { throw CancellationError() }
        arrivalDeclared = true
        return message
    }

    // MARK: - Cloud Models

    private static let cloudTools = [
        AITool(name: "navigateToGridPoint",
               description: "Navigate the robot toward a target world coordinate. Choose a point 1–3 meters ahead in the direction of the goal.",
               parameters: [
                .init(name: "x", type: "number", description: "World X coordinate to navigate toward, in meters from the AR origin"),
                .init(name: "y", type: "number", description: "World Y coordinate to navigate toward, in meters from the AR origin"),
                .init(name: "reason", type: "string", description: "Brief explanation of why this point was chosen and what you see in the camera"),
               ]),
        AITool(name: "declareArrived",
               description: "Declare that the robot has arrived at the destination. Only call this when the camera view confirms you are at the goal location.",
               parameters: [.init(name: "message", type: "string", description: "Brief statement confirming what you see that indicates arrival")]),
        AITool(name: "storeLandmark",
               description: "Save a named object or place at its world coordinates so it can be navigated to later by name (e.g. 'fridge', 'couch', 'front door').",
               parameters: [
                .init(name: "name", type: "string", description: "Name of the object or place (e.g. 'fridge', 'couch', 'front door')"),
                .init(name: "x", type: "number", description: "World X coordinate of the object in meters"),
                .init(name: "y", type: "number", description: "World Y coordinate of the object in meters"),
               ]),
    ]

    /// Runs one tool call from a cloud model. Bad arguments go back to the model as text so it can try again.
    func perform(_ call: AIToolCall, generation: UUID) throws -> String {
        switch call.name {
        case "navigateToGridPoint":
            guard let x = call.number("x"), let y = call.number("y") else { return "Error: x and y must be numbers." }
            return try navigate(x: x, y: y, reason: call.string("reason") ?? "", generation: generation)
        case "declareArrived":
            return try declareArrived(message: call.string("message") ?? "Arrived.", generation: generation)
        case "storeLandmark":
            guard let name = call.string("name"), !name.isEmpty, let x = call.number("x"), let y = call.number("y") else {
                return "Error: name must be text, and x and y must be numbers."
            }
            return try storeLandmark(name: name, x: x, y: y, generation: generation)
        default:
            return "Error: there is no tool named \(call.name)."
        }
    }

    /// One navigation step with a cloud model: send the prompt and camera frame, run the tools it calls.
    /// The step ends once it has set a target or declared arrival; their results go out with the next step's prompt.
    private func cloudStep(_ conversation: inout AINavigationConversation, prompt: String, image: CGImage?, generation: UUID) async throws {
        conversation.addUser(text: prompt, jpeg: image.flatMap(Self.jpeg))
        for _ in 0..<4 {
            let (data, response) = try await URLSession.shared.data(for: conversation.request())
            guard accepts(generation) else { throw CancellationError() }
            let reply = try conversation.addReply(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            guard !reply.toolCalls.isEmpty else { return }
            var results: [(call: AIToolCall, text: String)] = []
            var acted = false
            for call in reply.toolCalls {
                results.append((call, try perform(call, generation: generation)))
                if call.name == "navigateToGridPoint" || call.name == "declareArrived" { acted = true }
            }
            conversation.addToolResults(results)
            if acted { return }
        }
    }

    /// The camera frame as an upright JPEG no longer than 1024 px, which is plenty for a model to recognize a room.
    private static func jpeg(_ image: CGImage) -> Data? {
        let orientation: UIImage.Orientation
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: orientation = .up
        case .landscapeLeft: orientation = .down
        case .portraitUpsideDown: orientation = .left
        default: orientation = .right
        }
        let source = UIImage(cgImage: image, scale: 1, orientation: orientation)
        let scale = min(1, 1024 / max(source.size.width, source.size.height))
        let size = CGSize(width: (source.size.width * scale).rounded(), height: (source.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.6)
    }

    // MARK: - Navigation Loop

    private func runLoop(goal: String, generation: UUID, access: AIModelAccess? = nil) async {
        guard accepts(generation) else { return }
        let instructions = """
            You are the navigation brain of a robotic car equipped with a LiDAR/camera iPhone. \
            Your job is to navigate the car to the described destination by issuing a series of \
            short navigation moves.

            At each step you receive:
            - The navigation goal (natural language description)
            - Your current world position (x, y in meters) and heading (degrees, 0 = +Y, 90 = +X)
            - A summary of the occupancy grid near you
            - Known landmarks already mapped in the scene
            - The current camera view labeled "camera"

            Rules:
            - Call navigateToGridPoint with a point 1–3 meters ahead, in the direction of the goal.
            - Use the camera image to identify the destination (furniture, doors, rooms, etc.).
            - If a known landmark matches the goal, navigate toward its stored coordinates.
            - When you can clearly identify an object (fridge, couch, door, etc.) call storeLandmark \
              with its approximate world coordinates so it can be reused later.
            - After each move you will be re-evaluated with a fresh camera image.
            - When the camera view confirms you are at or very near the destination, call declareArrived.
            - If unsure, make reasonable forward progress toward where you think the goal is.
            """
        let session = access == nil ? LanguageModelSession(
            tools: [NavigateToGridPointTool(generation: generation), DeclareArrivedTool(generation: generation), StoreLandmarkTool(generation: generation)],
            instructions: instructions
        ) : nil
        var conversation = access.map { AINavigationConversation(access: $0, system: instructions, tools: Self.cloudTools) }

        var step = 0
        let maxSteps = 20

        while accepts(generation) && step < maxSteps {
            guard let grid = occupancyGrid else {
                finish(generation, event: "error", text: "Navigation map is unavailable.")
                return
            }
            let pos = grid.devicePosition
            let gridDesc = buildGridDescription(grid: grid)
            let cameraImage = captureCurrentCameraFrame()

            let landmarks = SceneLandmarkStore.shared.summary()
            let promptText = """
            Goal: \(goal)
            Step: \(step + 1) of \(maxSteps)
            Position: x=\(String(format: "%.2f", pos.x))m, y=\(String(format: "%.2f", pos.y))m
            Heading: \(String(format: "%.0f", pos.heading * 180 / .pi))°
            \(gridDesc)
            Known landmarks: \(landmarks)

            Look at the camera image and decide your next navigation action.
            """

            onStatusChanged?("NL step \(step + 1): thinking…")
            onEvent?("progress", "Step \(step + 1): thinking...")

            do {
                if conversation != nil {
                    try await cloudStep(&conversation!, prompt: promptText, image: cameraImage, generation: generation)
                } else if #available(iOS 27, *), let session, let cgImage = cameraImage {
                    try await session.respond {
                        promptText
                        Attachment(cgImage).label("camera")
                    }
                } else if let session {
                    try await session.respond(to: promptText)
                }
            } catch {
                guard accepts(generation) else { return }
                let offline = (error as? URLError).map { "Couldn't reach \(access?.label ?? "the model"): \($0.localizedDescription)" }
                finish(generation, event: "error", text: offline ?? error.localizedDescription)
                return
            }

            guard accepts(generation) else { return }
            if arrivalDeclared || Task.isCancelled { break }

            // Wait for PathNavigator to start and complete navigation
            onStatusChanged?("NL step \(step + 1): navigating…")
            onEvent?("progress", "Step \(step + 1): navigating...")
            await waitForNavigation()

            guard accepts(generation) else { return }
            step += 1
        }

        guard accepts(generation) else { return }
        if arrivalDeclared {
            finish(generation, event: "arrived", text: "The navigation model reports arrival.")
        } else {
            finish(generation, event: "completed", text: "Navigation step limit reached; arrival was not confirmed.")
        }
    }

    private func finish(_ generation: UUID, event: String, text: String) {
        guard accepts(generation) else { return }
        PathNavigator.shared.stopNavigation()
        isRunning = false
        navigationTask = nil
        onStatusChanged?(text)
        onEvent?(event, text)
        onEvent = nil
        commandID = nil
        arrivalDeclared = false
    }

    #if DEBUG
    static func runLifecycleChecks() async {
        let navigator = shared
        precondition(navigator.occupancyGrid == nil)
        var firstEvents: [String] = []
        var secondEvents: [String] = []
        navigator.start(command: "First", commandID: UUID()) { event, _ in firstEvents.append(event) }
        let oldGeneration = navigator.generation
        let secondID = UUID()
        navigator.start(command: "Second", commandID: secondID) { event, _ in secondEvents.append(event) }
        precondition(firstEvents == ["accepted", "stopped"])
        precondition(!navigator.accepts(oldGeneration))
        navigator.stop(commandID: UUID())
        precondition(navigator.isRunning)
        navigator.stop(commandID: secondID)
        precondition(secondEvents == ["accepted", "stopped"])
        for _ in 0..<5 { await Task.yield() }
        precondition(secondEvents == ["accepted", "stopped"] && !navigator.isRunning)
        var errors: [String] = []
        navigator.start(command: "Missing map", commandID: UUID()) { event, _ in errors.append(event) }
        let generation = navigator.generation
        await navigator.runLoop(goal: "Missing map", generation: generation)
        precondition(errors == ["accepted", "error"] && !navigator.isRunning)
        navigator.stop()
        print("PASS: correlated navigation supersession, scoped Stop, cancelled generations and terminal map errors")
    }
    #endif

    // MARK: - Helpers

    private func captureCurrentCameraFrame() -> CGImage? {
        guard let pixelBuffer = arSession?.currentFrame?.capturedImage else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }

    private func buildGridDescription(grid: OccupancyGrid) -> String {
        let pos = grid.devicePosition
        let heading = pos.heading
        let step: Float = 0.15
        let reach: Float = 2.5

        var forwardFree = 0
        var forwardBlocked = false
        var dist: Float = step
        while dist <= reach {
            let wx = pos.x + sin(heading) * dist
            let wy = pos.y + cos(heading) * dist
            let state = grid.getState(worldX: wx, worldY: wy)
            if state == .occupied { forwardBlocked = true; break }
            if state == .free { forwardFree += 1 }
            dist += step
        }

        let obstacleStatus = forwardBlocked ? "obstacle \(String(format: "%.1f", dist))m ahead" : "path clear"
        return "Grid: \(obstacleStatus), \(forwardFree) free cells forward, total mapped: \(grid.freeCount) free + \(grid.occupiedCount) occupied"
    }

    private func waitForNavigation() async {
        // Give LiDARViewController time to plan and start the path
        let deadline = Date().addingTimeInterval(3.0)
        while PathNavigator.shared.state == .idle, Date() < deadline {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Now wait for the active navigation to finish
        while PathNavigator.shared.state == .navigating || PathNavigator.shared.state == .paused {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
