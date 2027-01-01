// A window of views that draw each frame by a display link of their own, and how often each has (tests/mac/test_asleep.py).
import MetalKit
import SceneKit
import SpriteKit

final class Moving: NSObject, MTKViewDelegate, SCNSceneRendererDelegate, SKSceneDelegate {
  static let shared = Moving()
  let lock = NSLock()
  var drawn = ["Metal": 0, "SceneKit": 0, "SpriteKit": 0]
  func count(_ kind: String) {
    lock.withLock { drawn[kind]! += 1 }
  }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
  func draw(in view: MTKView) { count("Metal") }
  func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) { count("SceneKit") }
  func update(_ time: TimeInterval, for scene: SKScene) { count("SpriteKit") }
}

extension Probe {
  @objc static func drawn() -> [String: Int] { Moving.shared.lock.withLock { Moving.shared.drawn } }
  @objc static func moving() {
    let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 300, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Moving"
    let metal = MTKView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), device: MTLCreateSystemDefaultDevice())
    metal.delegate = Moving.shared
    let scene = SCNView(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
    scene.scene = SCNScene()
    scene.delegate = Moving.shared
    scene.rendersContinuously = true
    let sprites = SKView(frame: NSRect(x: 200, y: 0, width: 100, height: 100)), sprite = SKScene(size: sprites.frame.size)
    sprite.delegate = Moving.shared
    sprites.presentScene(sprite)
    [metal, scene, sprites].forEach(w.contentView!.addSubview)
    w.makeKeyAndOrderFront(nil)
  }
}
