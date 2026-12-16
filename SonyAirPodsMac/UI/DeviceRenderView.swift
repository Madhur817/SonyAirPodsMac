//
//  DeviceRenderView.swift
//  SonyAirPodsMac
//
//  A slowly turning 3D model of the connected device for the main window:
//  a pair of earbuds for true-wireless models, a headband headset otherwise.
//  The geometry is built from SceneKit primitives at runtime, so the app
//  ships no third-party product artwork. Drag to rotate.
//

import SwiftUI
import SceneKit

/// Body colour of the rendered model (the headset doesn't report its colour).
enum DeviceFinish: String, CaseIterable, Identifiable {
    case black, white, blue, sand, silver

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: return "Black"
        case .white: return "White"
        case .blue: return "Blue"
        case .sand: return "Sand"
        case .silver: return "Silver"
        }
    }

    var body: NSColor {
        switch self {
        case .black: return NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        case .white: return NSColor(calibratedRed: 0.90, green: 0.89, blue: 0.87, alpha: 1)
        case .blue: return NSColor(calibratedRed: 0.27, green: 0.36, blue: 0.52, alpha: 1)
        case .sand: return NSColor(calibratedRed: 0.80, green: 0.72, blue: 0.58, alpha: 1)
        case .silver: return NSColor(calibratedRed: 0.70, green: 0.71, blue: 0.73, alpha: 1)
        }
    }

    /// Ear tips / cushions: a softer, darker variant.
    var soft: NSColor {
        switch self {
        case .black: return NSColor(calibratedWhite: 0.07, alpha: 1)
        case .white: return NSColor(calibratedWhite: 0.80, alpha: 1)
        case .blue: return NSColor(calibratedRed: 0.20, green: 0.27, blue: 0.40, alpha: 1)
        case .sand: return NSColor(calibratedRed: 0.70, green: 0.62, blue: 0.49, alpha: 1)
        case .silver: return NSColor(calibratedWhite: 0.55, alpha: 1)
        }
    }

    static let storageKey = "deviceFinish"
}

struct DeviceRenderView: NSViewRepresentable {
    let form: DeviceForm
    let finish: DeviceFinish
    var autoRotate = true

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = false
        view.scene = Self.makeScene(form: form, finish: finish, autoRotate: autoRotate)
        context.coordinator.key = Self.key(form, finish)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let key = Self.key(form, finish)
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        view.scene = Self.makeScene(form: form, finish: finish, autoRotate: autoRotate)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var key = ""
    }

    private static func key(_ form: DeviceForm, _ finish: DeviceFinish) -> String {
        "\(form)-\(finish.rawValue)"
    }

    // MARK: Scene

    static func makeScene(form: DeviceForm, finish: DeviceFinish, autoRotate: Bool) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = NSColor.clear

        let model = form == .earbuds ? makeEarbuds(finish) : makeHeadphones(finish)
        let pivot = SCNNode()
        pivot.addChildNode(model)
        scene.rootNode.addChildNode(pivot)

        if autoRotate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let turn = SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 24)
            pivot.runAction(.repeatForever(turn))
        }

        // Camera
        let camera = SCNCamera()
        camera.fieldOfView = 30
        camera.wantsHDR = true
        camera.bloomIntensity = 0.15
        let cameraNode = SCNNode()
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.25, 6.2)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cameraNode)

        // Lights: soft key, cool rim, gentle fill.
        addLight(to: scene, type: .directional, intensity: 900, color: .white,
                 euler: SCNVector3(-0.6, 0.5, 0))
        addLight(to: scene, type: .directional, intensity: 650,
                 color: NSColor(calibratedRed: 0.70, green: 0.68, blue: 1.0, alpha: 1),
                 euler: SCNVector3(0.3, CGFloat.pi * 0.85, 0))
        addLight(to: scene, type: .ambient, intensity: 260,
                 color: NSColor(calibratedWhite: 0.9, alpha: 1), euler: nil)
        return scene
    }

    private static func addLight(to scene: SCNScene, type: SCNLight.LightType, intensity: CGFloat,
                                 color: NSColor, euler: SCNVector3?) {
        let light = SCNLight()
        light.type = type
        light.intensity = intensity
        light.color = color
        let node = SCNNode()
        node.light = light
        if let euler = euler { node.eulerAngles = euler }
        scene.rootNode.addChildNode(node)
    }

    private static func material(_ color: NSColor, roughness: CGFloat, metalness: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        return m
    }

    // MARK: Earbuds

    private static func makeEarbuds(_ finish: DeviceFinish) -> SCNNode {
        let root = SCNNode()
        let left = makeEarbud(finish)
        left.position = SCNVector3(-0.62, 0, 0)
        left.eulerAngles = SCNVector3(0.15, 0.55, 0.1)
        let right = makeEarbud(finish)
        right.position = SCNVector3(0.62, 0, 0)
        right.eulerAngles = SCNVector3(0.15, -0.55, -0.1)
        right.scale = SCNVector3(-1, 1, 1) // mirror image
        root.addChildNode(left)
        root.addChildNode(right)
        root.scale = SCNVector3(1.25, 1.25, 1.25)
        return root
    }

    /// A compact round bud: shell, flat touch face with a seam ring and an
    /// angled silicone tip.
    private static func makeEarbud(_ finish: DeviceFinish) -> SCNNode {
        let bud = SCNNode()

        let shell = SCNSphere(radius: 0.48)
        shell.segmentCount = 64
        shell.materials = [material(finish.body, roughness: 0.42)]
        let shellNode = SCNNode(geometry: shell)
        shellNode.scale = SCNVector3(1, 0.92, 0.72)
        bud.addChildNode(shellNode)

        let face = SCNCylinder(radius: 0.40, height: 0.08)
        face.radialSegmentCount = 64
        face.materials = [material(finish.body.blended(withFraction: 0.12, of: .white) ?? finish.body,
                                   roughness: 0.25, metalness: 0.1)]
        let faceNode = SCNNode(geometry: face)
        faceNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        faceNode.position = SCNVector3(0, 0, 0.32)
        bud.addChildNode(faceNode)

        let seam = SCNTorus(ringRadius: 0.40, pipeRadius: 0.012)
        seam.materials = [material(finish.soft, roughness: 0.6)]
        let seamNode = SCNNode(geometry: seam)
        seamNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        seamNode.position = SCNVector3(0, 0, 0.36)
        bud.addChildNode(seamNode)

        let nozzle = SCNCylinder(radius: 0.14, height: 0.3)
        nozzle.materials = [material(finish.body, roughness: 0.5)]
        let nozzleNode = SCNNode(geometry: nozzle)
        nozzleNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        nozzleNode.position = SCNVector3(0.08, -0.04, -0.42)
        bud.addChildNode(nozzleNode)

        let tip = SCNCapsule(capRadius: 0.2, height: 0.42)
        tip.materials = [material(finish.soft, roughness: 0.85)]
        let tipNode = SCNNode(geometry: tip)
        tipNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        tipNode.position = SCNVector3(0.1, -0.05, -0.6)
        tipNode.scale = SCNVector3(1, 0.8, 1)
        bud.addChildNode(tipNode)

        // Small microphone dot on the face.
        let mic = SCNSphere(radius: 0.025)
        mic.materials = [material(.black, roughness: 0.9)]
        let micNode = SCNNode(geometry: mic)
        micNode.position = SCNVector3(0.22, 0.2, 0.37)
        bud.addChildNode(micNode)

        return bud
    }

    // MARK: Headphones

    private static func makeHeadphones(_ finish: DeviceFinish) -> SCNNode {
        let root = SCNNode()
        let radius: CGFloat = 1.05
        let bandWidth: CGFloat = 0.28

        // Headband: an extruded arc with rounded edges.
        let outer = radius + 0.07
        let inner = radius - 0.07
        let start = CGFloat.pi * 0.06
        let end = CGFloat.pi * 0.94
        let path = NSBezierPath()
        path.appendArc(withCenter: .zero, radius: outer,
                       startAngle: start * 180 / .pi, endAngle: end * 180 / .pi, clockwise: false)
        path.appendArc(withCenter: .zero, radius: inner,
                       startAngle: end * 180 / .pi, endAngle: start * 180 / .pi, clockwise: true)
        path.close()
        path.flatness = 0.005
        let band = SCNShape(path: path, extrusionDepth: bandWidth)
        band.chamferRadius = 0.05
        band.materials = [material(finish.body, roughness: 0.5)]
        let bandNode = SCNNode(geometry: band)
        bandNode.position = SCNVector3(0, -0.15, 0)
        root.addChildNode(bandNode)

        // Cushion on the inside of the band.
        let padPath = NSBezierPath()
        padPath.appendArc(withCenter: .zero, radius: inner + 0.01,
                          startAngle: 40, endAngle: 140, clockwise: false)
        padPath.appendArc(withCenter: .zero, radius: inner - 0.07,
                          startAngle: 140, endAngle: 40, clockwise: true)
        padPath.close()
        padPath.flatness = 0.005
        let pad = SCNShape(path: padPath, extrusionDepth: bandWidth * 0.8)
        pad.chamferRadius = 0.03
        pad.materials = [material(finish.soft, roughness: 0.9)]
        let padNode = SCNNode(geometry: pad)
        padNode.position = bandNode.position
        root.addChildNode(padNode)

        for side in [-1.0, 1.0] as [CGFloat] {
            let x = side * radius * cos(start) * 0.98
            let y = -0.15 + radius * sin(start) - 0.25

            // Slider arm.
            let arm = SCNBox(width: 0.08, height: 0.5, length: 0.12, chamferRadius: 0.03)
            arm.materials = [material(finish.body.blended(withFraction: 0.2, of: .gray) ?? finish.body,
                                      roughness: 0.3, metalness: 0.4)]
            let armNode = SCNNode(geometry: arm)
            armNode.position = SCNVector3(x, y + 0.12, 0)
            root.addChildNode(armNode)

            // Ear cup: oval shell, cushion ring and a flat outer plate.
            let cup = SCNNode()
            cup.position = SCNVector3(x + side * 0.04, y - 0.38, 0)

            let shell = SCNSphere(radius: 0.42)
            shell.segmentCount = 64
            shell.materials = [material(finish.body, roughness: 0.45)]
            let shellNode = SCNNode(geometry: shell)
            shellNode.scale = SCNVector3(0.45, 1.15, 0.9)
            cup.addChildNode(shellNode)

            let cushion = SCNTorus(ringRadius: 0.3, pipeRadius: 0.11)
            cushion.ringSegmentCount = 64
            cushion.materials = [material(finish.soft, roughness: 0.95)]
            let cushionNode = SCNNode(geometry: cushion)
            cushionNode.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
            cushionNode.scale = SCNVector3(1, 1.2, 0.95)
            cushionNode.position = SCNVector3(-side * 0.17, 0, 0)
            cup.addChildNode(cushionNode)

            let plate = SCNCylinder(radius: 0.3, height: 0.02)
            plate.radialSegmentCount = 64
            plate.materials = [material(finish.body.blended(withFraction: 0.1, of: .white) ?? finish.body,
                                        roughness: 0.3, metalness: 0.15)]
            let plateNode = SCNNode(geometry: plate)
            plateNode.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
            plateNode.scale = SCNVector3(1.15, 1, 0.9)
            plateNode.position = SCNVector3(side * 0.19, 0, 0)
            cup.addChildNode(plateNode)

            root.addChildNode(cup)
        }

        root.position = SCNVector3(0, 0.1, 0)
        root.scale = SCNVector3(1.05, 1.05, 1.05)
        return root
    }
}
