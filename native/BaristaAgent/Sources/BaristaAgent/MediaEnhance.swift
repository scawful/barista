import AVFoundation
import AppKit
import SwiftUI

/// Owned enhancement presets backed by the user's configured compute fleet
/// (`~/.config/barista/ai_fleet.json`).
enum EnhancePreset: String, CaseIterable, Identifiable {
  case photoClarity = "photo_clarity"
  case ultra4x = "ultra_4x"
  case anime = "anime"
  case pixelArt = "pixel_art"
  case lowLightDenoise = "low_light_denoise"
  case videoRestore = "video_restore"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .photoClarity: return "Photo Clarity 2×"
    case .ultra4x: return "Ultra Crisp 4×"
    case .anime: return "Anime & Art"
    case .pixelArt: return "Pixel Art Crisp"
    case .lowLightDenoise: return "Low-Light Denoise"
    case .videoRestore: return "Video Restore"
    }
  }

  var symbol: String {
    switch self {
    case .photoClarity: return "camera.filters"
    case .ultra4x: return "sparkles"
    case .anime: return "paintpalette"
    case .pixelArt: return "square.grid.3x3"
    case .lowLightDenoise: return "moon.stars"
    case .videoRestore: return "film.stack"
    }
  }
}

enum EnhanceLook: String, CaseIterable, Identifiable {
  case none = "none"
  case filmic35mm = "filmic_35mm"
  case cyberNoir = "cyber_noir"
  case goldenHour = "golden_hour"
  case animeVivid = "anime_vivid"
  case crispEditorial = "crisp_editorial"
  case bwSilver = "bw_silver"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .none: return "Natural (None)"
    case .filmic35mm: return "Filmic 35mm"
    case .cyberNoir: return "Cyber Noir"
    case .goldenHour: return "Golden Hour"
    case .animeVivid: return "Anime Vivid"
    case .crispEditorial: return "Crisp Editorial"
    case .bwSilver: return "B&W Silver"
    }
  }
}

enum EnhanceModelChoice: String, CaseIterable, Identifiable {
  case auto = "auto"
  case ultrasharp = "ultrasharp_4x"
  case realesrganPhoto = "realesrgan_x4plus"
  case realesrganAnime = "realesrgan_anime"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: return "Auto Best Model"
    case .ultrasharp: return "4x-UltraSharp (Detail)"
    case .realesrganPhoto: return "Real-ESRGAN x4+ (Photo)"
    case .realesrganAnime: return "Real-ESRGAN x4+ Anime"
    }
  }
}

enum EnhanceVideoFPS: String, CaseIterable, Identifiable {
  case original = "original"
  case fps60 = "60"
  case fps120 = "120"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .original: return "Original"
    case .fps60: return "60 fps"
    case .fps120: return "120 fps"
    }
  }
}

enum EnhanceVideoCodec: String, CaseIterable, Identifiable {
  case hevc = "hevc"
  case h264 = "h264"
  case prores = "prores"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .hevc: return "HEVC 10-bit"
    case .h264: return "H.264"
    case .prores: return "ProRes 422 HQ"
    }
  }
}

enum OutputImageFormat: String, CaseIterable, Identifiable {
  case auto, png, jpg, webp, tiff
  var id: String { rawValue }
  var title: String {
    switch self {
    case .auto: return "Match Source"
    case .png: return "PNG (Lossless)"
    case .jpg: return "JPEG (94%)"
    case .webp: return "WebP"
    case .tiff: return "TIFF"
    }
  }
}

enum GenAspectChoice: String, CaseIterable, Identifiable {
  case square = "1:1"
  case wide = "16:9"
  case portrait = "9:16"
  case photo4x3 = "4:3"
  case editorial3x4 = "3:4"
  case classic3x2 = "3:2"
  case vertical2x3 = "2:3"

  var id: String { rawValue }
  var title: String { rawValue }

  var pixelDimsLabel: String {
    switch self {
    case .square: return "1024×1024"
    case .wide: return "1344×768"
    case .portrait: return "768×1344"
    case .photo4x3: return "1152×896"
    case .editorial3x4: return "896×1152"
    case .classic3x2: return "1216×832"
    case .vertical2x3: return "832×1216"
    }
  }
}

enum VideoGenMode: String, CaseIterable, Identifiable {
  case auto = "auto"
  case neuralI2V = "neural_i2v"
  case neuralV2V = "neural_v2v"
  case firstLastBridge = "first_last_bridge"
  case stitchBridge = "stitch_bridge"
  case multiContextGen = "multi_context_gen"
  case extendClip = "extend_clip"
  case hybridRestyleMotion = "hybrid_restyle_motion"
  case v2vRestyle = "v2v_restyle"
  case cinematicMotion = "cinematic_motion"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .auto: return "Auto Best (GPU + Motion)"
    case .neuralI2V: return "Animate Still (Neural I2V)"
    case .neuralV2V: return "Transform Video (Neural V2V)"
    case .firstLastBridge: return "First → Last Frame Bridge"
    case .stitchBridge: return "Multi-Clip Stitch + AI Bridge"
    case .multiContextGen: return "Multi-Source Context Synthesis"
    case .extendClip: return "Extend Existing Clip (+3–5s)"
    case .hybridRestyleMotion: return "GPU Restyle + Smooth Motion"
    case .v2vRestyle: return "Video Grade & Slow-Mo"
    case .cinematicMotion: return "Local Motion Synthesis"
    }
  }

  var shortTitle: String {
    switch self {
    case .auto: return "Auto Best"
    case .neuralI2V: return "Animate Still"
    case .neuralV2V: return "Restyle Video"
    case .firstLastBridge: return "A → B Bridge"
    case .stitchBridge: return "Stitch + Bridge"
    case .multiContextGen: return "Multi-Context"
    case .extendClip: return "Extend Clip"
    case .hybridRestyleMotion: return "Restyle + Pan"
    case .v2vRestyle: return "Grade & Speed"
    case .cinematicMotion: return "Local Motion"
    }
  }

  var subtitle: String {
    switch self {
    case .auto: return "Automatically picks your best local or GPU video engine."
    case .neuralI2V: return "Generates real subject & camera motion from a photo or frame."
    case .neuralV2V: return "Transforms an entire video clip by prompt while preserving motion."
    case .firstLastBridge: return "Generates a continuous AI bridge connecting Start → End frames."
    case .stitchBridge: return "Stitches 2+ clips/images with AI-generated in-between transition scenes."
    case .multiContextGen: return "Fuses visual DNA, motifs & lighting from 2+ sources into a unique video."
    case .extendClip: return "Extracts the final frame, generates a continuation, and joins seamlessly."
    case .hybridRestyleMotion: return "Restyles a keyframe with GPU diffusion then synthesizes smooth motion."
    case .v2vRestyle: return "Fast Apple VideoToolbox color grading and smooth slow-motion."
    case .cinematicMotion: return "Instant offline camera motion synthesis on Apple Silicon."
    }
  }

  var symbol: String {
    switch self {
    case .auto: return "sparkles"
    case .neuralI2V: return "play.rectangle.on.rectangle"
    case .neuralV2V: return "dial.medium"
    case .firstLastBridge: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
    case .stitchBridge: return "film.stack"
    case .multiContextGen: return "square.3.layers.3d.down.right"
    case .extendClip: return "plus.rectangle.on.rectangle"
    case .hybridRestyleMotion: return "paintbrush.pointed"
    case .v2vRestyle: return "dial.medium"
    case .cinematicMotion: return "video"
    }
  }

  var usesNeuralDiffusion: Bool {
    switch self {
    case .auto, .neuralI2V, .neuralV2V, .firstLastBridge, .stitchBridge, .multiContextGen, .extendClip: return true
    case .hybridRestyleMotion, .v2vRestyle, .cinematicMotion: return false
    }
  }

  var usesMultiSource: Bool {
    self == .stitchBridge || self == .multiContextGen
  }

  var inputRequirement: String {
    switch self {
    case .auto: return "1 photo, 1 video, or 2+ clips (auto-picks best engine)"
    case .neuralI2V: return "1 photo or frame (Start Frame) + motion prompt"
    case .neuralV2V: return "1 video clip to transform + style/subject prompt"
    case .firstLastBridge: return "1 Start Frame (staged) + 1 End Frame (chosen below)"
    case .stitchBridge: return "2+ clips or frames in playback order (keeps originals & audio)"
    case .multiContextGen: return "2–3 focused references (blends DNA or morphs in order)"
    case .extendClip: return "1 existing video clip to continue seamlessly (+3–5s)"
    case .hybridRestyleMotion: return "1 photo to GPU-restyle, then smoothly animate locally"
    case .v2vRestyle: return "1 video clip for fast Apple VideoToolbox grade & slow-mo"
    case .cinematicMotion: return "1 photo for instant offline pan/zoom/parallax on Apple Silicon"
    }
  }
}

enum VideoMotionEnergy: String, CaseIterable, Identifiable {
  case subtle = "subtle"
  case natural = "natural"
  case dynamic = "dynamic"
  case cinematicAction = "cinematic_action"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .subtle: return "Subtle"
    case .natural: return "Natural"
    case .dynamic: return "Dynamic"
    case .cinematicAction: return "High Action"
    }
  }
}

enum NeuralCameraMove: String, CaseIterable, Identifiable {
  case auto = "auto"
  case handheldFollow = "handheld_follow"
  case orbit360 = "orbit_360"
  case dollyIn = "dolly_in"
  case dollyOut = "dolly_out"
  case trackingPan = "tracking_pan"
  case craneRise = "crane_rise"
  case whipDynamic = "whip_dynamic"
  case lockedTripod = "locked_tripod"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .auto: return "Auto (From Prompt)"
    case .handheldFollow: return "Eye-Level Handheld"
    case .orbit360: return "Slow Side Arc / Orbit"
    case .dollyIn: return "Slow Natural Push-In"
    case .dollyOut: return "Gentle Pull-Back"
    case .trackingPan: return "Smooth Walking Follow"
    case .craneRise: return "Gentle Vertical Tilt-Up"
    case .whipDynamic: return "Lively Documentary Follow"
    case .lockedTripod: return "Steady Locked Tripod"
    }
  }
}

enum VideoSubjectAction: String, CaseIterable, Identifiable {
  case auto = "auto"
  case turnToCamera = "turn_to_camera"
  case walkingStride = "walking_stride"
  case expressiveTalk = "expressive_talk"
  case hairWind = "hair_wind"
  case danceSpin = "dance_spin"
  case athleticAction = "athletic_action"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .auto: return "From Prompt Only"
    case .turnToCamera: return "Head Turn & Eye Contact"
    case .walkingStride: return "Natural Walking Pace"
    case .expressiveTalk: return "Relaxed Conversation & Hands"
    case .hairWind: return "Subtle Posture & Hair Breeze"
    case .danceSpin: return "Casual Half-Turn / Sway"
    case .athleticAction: return "Active Stride & Motion"
    }
  }
}

/// Prompt-aware workflow plan automatically inferred from staged inputs + prompt text + Subject Pack.
struct WorkflowIntentPlan: Equatable {
  let resolvedMode: VideoGenMode
  let resolvedStrategy: MultiContextStrategy?
  let resolvedTwoStage: Bool
  let inferredEnergy: VideoMotionEnergy?
  let inferredAspect: GenAspectChoice?
  let endFrameURL: URL?
  let headline: String
  let detail: String

  static func infer(
    prompt rawPrompt: String,
    sources: [URL],
    explicitEndFrame: URL?,
    hasTrainedImageLoRA: Bool,
    hasTrainedVideoLoRA: Bool
  ) -> WorkflowIntentPlan {
    let p = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let videos = sources.filter { ViewerKind.of($0) == .video }
    let images = sources.filter { ViewerKind.of($0) == .image }

    func hasAny(_ words: [String]) -> Bool {
      words.contains { p.contains($0) }
    }

    let inferredAspect: GenAspectChoice? = {
      if hasAny(["full body", "full-body", "head to toe", "head-to-toe", "standing", "walking", "outfit", "shoes", "jeans", "dress", "leaning"]) {
        return .vertical2x3
      }
      if hasAny(["close-up", "close up", "headshot", "portrait", "face", "eyes", "shoulders"]) {
        return .editorial3x4
      }
      if hasAny(["wide shot", "widescreen", "landscape", "environment", "street scene"]) {
        return .wide
      }
      return nil
    }()

    let inferredEnergy: VideoMotionEnergy? = {
      if hasAny(["subtle", "calm", "gentle", "quiet", "breathing", "still", "slight smile", "soft glance"]) {
        return .subtle
      }
      if hasAny(["running", "jumping", "sprint", "athletic", "fast", "energetic", "dancing"]) {
        return .cinematicAction
      }
      if hasAny(["walking", "turning", "stepping", "gesturing", "reaching", "over shoulder", "mid-stride"]) {
        return .dynamic
      }
      return nil
    }()

    let wantsExtend = hasAny(["extend", "continue", "keep going", "longer", "next few seconds", "after this"])
    let wantsMotionTransfer = hasAny(["same motion", "copy motion", "copy movement", "move like", "restyle", "swap", "replace person", "transform video", "using this video", "motion from"])
    let wantsBridge = hasAny(["stitch", "bridge", "between", "transition", "morph", "connect", "first to second", "from first", "turn into"])
    let wantsFusion = hasAny(["combine", "blend", "background from", "setting from", "location from", "outfit from", "place in", "merge"])
    let wantsAnimateExact = hasAny(["animate this", "bring this photo", "this exact photo", "keep this photo", "from this photo", "keep pose"])
    let describesNewScene = !p.isEmpty && !wantsAnimateExact && hasAny([
      "standing", "walking", "sitting", "seated", "leaning", "lounging", "full body", "full-body",
      "close-up", "portrait", "cafe", "street", "sidewalk", "beach", "balcony", "studio", "window",
      "park", "wearing", "jacket", "sweater", "dress", "shirt", "outfit", "outdoor", "indoor", "sunlight"
    ])

    // Case 1: Multiple videos staged -> Stitch + AI Bridge (unless user asked to restyle 1 clip)
    if videos.count >= 2 {
      return WorkflowIntentPlan(
        resolvedMode: .stitchBridge,
        resolvedStrategy: nil,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → Multi-Clip Stitch + AI Bridge (\(videos.count) clips)",
        detail: "Keeps your \(videos.count) video clips & audio intact and generates LTX-Video AI transitions between them."
      )
    }

    // Case 2: 1 video + ≥1 image (or Motion Transfer cue) -> Motion + Style V2V
    if videos.count == 1 && (!images.isEmpty || wantsMotionTransfer) {
      if wantsExtend && images.isEmpty {
        return WorkflowIntentPlan(
          resolvedMode: .extendClip,
          resolvedStrategy: nil,
          resolvedTwoStage: false,
          inferredEnergy: inferredEnergy,
          inferredAspect: inferredAspect,
          endFrameURL: nil,
          headline: "Auto Plan → Extend Existing Clip (Wan 2.2)",
          detail: "Extracts the exact final frame of \(videos[0].lastPathComponent) and generates a seamless continuation."
        )
      }
      if !images.isEmpty {
        return WorkflowIntentPlan(
          resolvedMode: .multiContextGen,
          resolvedStrategy: .motionStyleTransfer,
          resolvedTwoStage: false,
          inferredEnergy: inferredEnergy,
          inferredAspect: inferredAspect,
          endFrameURL: nil,
          headline: "Auto Plan → Motion + Style Transfer (LTX-Video V2V)",
          detail: "Uses \(videos[0].lastPathComponent) for real movement and locks Frame 1 with your \(hasTrainedImageLoRA ? "Subject LoRA & " : "")\(images.count) reference photo\(images.count == 1 ? "" : "s")."
        )
      }
      return WorkflowIntentPlan(
        resolvedMode: .neuralV2V,
        resolvedStrategy: nil,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → Transform Video (LTX-Video V2V)",
        detail: "Preserves movement from \(videos[0].lastPathComponent) while restyling to match your prompt."
      )
    }

    // Case 3: Single video only -> Extend if asked, otherwise V2V if prompt given, else Extend
    if videos.count == 1 {
      if wantsExtend || p.isEmpty {
        return WorkflowIntentPlan(
          resolvedMode: .extendClip,
          resolvedStrategy: nil,
          resolvedTwoStage: false,
          inferredEnergy: inferredEnergy,
          inferredAspect: inferredAspect,
          endFrameURL: nil,
          headline: "Auto Plan → Extend Existing Clip (Wan 2.2)",
          detail: "Continues naturally from the exact final frame of \(videos[0].lastPathComponent) with original audio preserved."
        )
      }
      return WorkflowIntentPlan(
        resolvedMode: .neuralV2V,
        resolvedStrategy: nil,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → Transform Video (LTX-Video V2V)",
        detail: "Applies your prompt across \(videos[0].lastPathComponent) while preserving the clip's natural choreography."
      )
    }

    // Case 4: Explicit End Frame or 2 images with bridge/transition cue -> First→Last Frame Bridge
    if let endF = explicitEndFrame, !images.isEmpty {
      return WorkflowIntentPlan(
        resolvedMode: .firstLastBridge,
        resolvedStrategy: nil,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: endF,
        headline: "Auto Plan → First → Last Frame Bridge (LTX-Video)",
        detail: "Generates a natural transition from \(images[0].lastPathComponent) to \(endF.lastPathComponent)."
      )
    }

    if images.count == 2 && wantsBridge {
      return WorkflowIntentPlan(
        resolvedMode: .firstLastBridge,
        resolvedStrategy: nil,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: images[1],
        headline: "Auto Plan → First → Last Frame Bridge (LTX-Video)",
        detail: "Generates a smooth transition connecting \(images[0].lastPathComponent) → \(images[1].lastPathComponent)."
      )
    }

    if images.count >= 3 && wantsBridge {
      return WorkflowIntentPlan(
        resolvedMode: .multiContextGen,
        resolvedStrategy: .storyMontage,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → Morph Chain (\(images.count) keyframes)",
        detail: "Transitions sequentially through all \(images.count) staged photos using LTX-Video."
      )
    }

    // Case 5: Multiple images with blend/scene fusion cue -> Fusion Scene
    if images.count >= 2 && (wantsFusion || !hasTrainedImageLoRA) {
      return WorkflowIntentPlan(
        resolvedMode: .multiContextGen,
        resolvedStrategy: .fusionSynthesis,
        resolvedTwoStage: false,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → Fusion Scene (Keyframe → Wan 2.2)",
        detail: "Combines visual motifs & lighting from your \(images.count) staged photos into one cohesive shot, then animates it."
      )
    }

    // Case 6: Trained Image LoRA + prompt describing a new pose/scene -> 2-Stage Txt2Img Keyframe -> Wan 2.2!
    if hasTrainedImageLoRA && describesNewScene {
      let frameHint = inferredAspect == .vertical2x3 ? "Full-Body" : (inferredAspect == .editorial3x4 ? "Portrait" : "Custom")
      return WorkflowIntentPlan(
        resolvedMode: .neuralI2V,
        resolvedStrategy: nil,
        resolvedTwoStage: true,
        inferredEnergy: inferredEnergy,
        inferredAspect: inferredAspect,
        endFrameURL: nil,
        headline: "Auto Plan → 2-Stage LoRA \(frameHint) Keyframe → Wan 2.2",
        detail: "Generates a fresh pose & scene from your prompt + Subject LoRA (+ Face Detail Pass), then animates with Wan 2.2\(hasTrainedVideoLoRA ? " + Video LoRA" : "")."
      )
    }

    // Case 7: Default for 1 photo (or "animate this photo") -> Animate Exact Photo with Wan 2.2!
    return WorkflowIntentPlan(
      resolvedMode: .neuralI2V,
      resolvedStrategy: nil,
      resolvedTwoStage: false,
      inferredEnergy: inferredEnergy,
      inferredAspect: inferredAspect,
      endFrameURL: nil,
      headline: "Auto Plan → Animate Active Photo (Wan 2.2 Neural I2V)",
      detail: images.first.map { "Animates \($0.lastPathComponent) directly with natural motion\(hasTrainedVideoLoRA ? " + Video LoRA" : "")." }
        ?? "Stage a photo or video, or describe a scene with a trained Subject Pack."
    )
  }
}

enum BridgeStyle: String, CaseIterable, Identifiable {
  case neural = "neural"
  case xfade = "xfade"
  case cut = "cut"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .neural: return "AI In-Between"
    case .xfade: return "Crossfade"
    case .cut: return "Clean Cut"
    }
  }

  var subtitle: String {
    switch self {
    case .neural: return "Generates a new AI video clip bridging the end of each clip to the start of the next."
    case .xfade: return "Fast normalized dissolve blending video and audio smoothly."
    case .cut: return "Zero-gap normalized join matching resolution, FPS, and audio."
    }
  }
}

enum MultiContextStrategy: String, CaseIterable, Identifiable {
  case fusionSynthesis = "fusion_synthesis"
  case motionStyleTransfer = "motion_style_transfer"
  case storyMontage = "story_montage"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .fusionSynthesis: return "Fusion Scene"
    case .motionStyleTransfer: return "Motion + Style"
    case .storyMontage: return "Morph Chain"
    }
  }

  var subtitle: String {
    switch self {
    case .fusionSynthesis: return "Extracts shared palette, lighting & VLM motifs from all inputs to synthesize a brand-new unique video."
    case .motionStyleTransfer: return "Uses Clip #1's motion choreography transformed with the palette & visual world of Clips #2–N."
    case .storyMontage: return "Weaves every staged source into one continuous dreamlike AI morph sequence."
    }
  }
}

/// Curated one-click workflow recipes surfaced in the AI Media Lab header strip.
struct AIStudioRecipe: Identifiable, Equatable {
  let id: String
  let title: String
  let subtitle: String
  let symbol: String
  let accent: Color
  let tab: MediaEnhanceModel.StudioTab
  let videoMode: VideoGenMode?
  let bridgeStyle: BridgeStyle?
  let contextStrategy: MultiContextStrategy?
  let enhancePreset: EnhancePreset?
  let scale: Int?
  let hiResFinish: Bool
  let fps: Int?
  let strength: Double?
  let look: EnhanceLook?

  static let all: [AIStudioRecipe] = [
    AIStudioRecipe(
      id: "stitch_neural",
      title: "Stitch + AI Bridge",
      subtitle: "Generate scenes between clips",
      symbol: "film.stack",
      accent: .orange,
      tab: .genVideo,
      videoMode: .stitchBridge,
      bridgeStyle: .neural,
      contextStrategy: nil,
      enhancePreset: nil,
      scale: nil,
      hiResFinish: false,
      fps: 24,
      strength: nil,
      look: nil
    ),
    AIStudioRecipe(
      id: "multi_context_fusion",
      title: "Multi-Source Fusion",
      subtitle: "Unique video from 2+ clips",
      symbol: "square.3.layers.3d.down.right",
      accent: .purple,
      tab: .genVideo,
      videoMode: .multiContextGen,
      bridgeStyle: nil,
      contextStrategy: .fusionSynthesis,
      enhancePreset: nil,
      scale: nil,
      hiResFinish: true,
      fps: 24,
      strength: 0.62,
      look: nil
    ),
    AIStudioRecipe(
      id: "story_morph",
      title: "Morph Chain",
      subtitle: "Continuous A → B → C dream morph",
      symbol: "sparkles.tv",
      accent: .pink,
      tab: .genVideo,
      videoMode: .multiContextGen,
      bridgeStyle: nil,
      contextStrategy: .storyMontage,
      enhancePreset: nil,
      scale: nil,
      hiResFinish: false,
      fps: 24,
      strength: nil,
      look: nil
    ),
    AIStudioRecipe(
      id: "animate_still",
      title: "Animate Still",
      subtitle: "Neural I2V + 2× UltraSharp",
      symbol: "play.rectangle.on.rectangle",
      accent: .cyan,
      tab: .genVideo,
      videoMode: .neuralI2V,
      bridgeStyle: nil,
      contextStrategy: nil,
      enhancePreset: nil,
      scale: nil,
      hiResFinish: true,
      fps: 24,
      strength: nil,
      look: nil
    ),
    AIStudioRecipe(
      id: "restyle_v2v",
      title: "Restyle Video",
      subtitle: "Neural V2V + keep audio",
      symbol: "dial.medium",
      accent: .indigo,
      tab: .genVideo,
      videoMode: .neuralV2V,
      bridgeStyle: nil,
      contextStrategy: nil,
      enhancePreset: nil,
      scale: nil,
      hiResFinish: false,
      fps: 24,
      strength: 0.58,
      look: nil
    ),
    AIStudioRecipe(
      id: "remix_image_sr",
      title: "Create / Remix + 2×",
      subtitle: "GPU Diffusion + UltraSharp",
      symbol: "photo.on.rectangle.angled",
      accent: .mint,
      tab: .genImage,
      videoMode: nil,
      bridgeStyle: nil,
      contextStrategy: nil,
      enhancePreset: nil,
      scale: 2,
      hiResFinish: false,
      fps: nil,
      strength: 0.55,
      look: nil
    ),
    AIStudioRecipe(
      id: "photo_4k",
      title: "4K Crisp Upscale",
      subtitle: "2× UltraSharp clarity pass",
      symbol: "camera.filters",
      accent: .teal,
      tab: .enhance,
      videoMode: nil,
      bridgeStyle: nil,
      contextStrategy: nil,
      enhancePreset: .photoClarity,
      scale: 2,
      hiResFinish: false,
      fps: nil,
      strength: nil,
      look: .crispEditorial
    ),
    AIStudioRecipe(
      id: "cinema_restore",
      title: "Cinema Restore",
      subtitle: "Denoise + 35mm film grade",
      symbol: "film",
      accent: .yellow,
      tab: .enhance,
      videoMode: nil,
      bridgeStyle: nil,
      contextStrategy: nil,
      enhancePreset: .videoRestore,
      scale: 2,
      hiResFinish: false,
      fps: nil,
      strength: nil,
      look: .filmic35mm
    ),
  ]
}

enum CameraMotionStyle: String, CaseIterable, Identifiable {
  case zoomIn = "zoom_in"
  case zoomOut = "zoom_out"
  case panLeft = "pan_left"
  case panRight = "pan_right"
  case orbit = "orbit"
  case subtleBreathe = "subtle_breathe"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .zoomIn: return "Slow Push In"
    case .zoomOut: return "Pull Back Reveal"
    case .panLeft: return "Pan Left"
    case .panRight: return "Pan Right"
    case .orbit: return "Cinematic Drift / Orbit"
    case .subtleBreathe: return "Subtle Living Still"
    }
  }
}

/// Manages user-local AI fleet configuration (`~/.config/barista/ai_fleet.json`)
/// and instant-startup cached probe snapshots (`~/.local/state/barista/ai_fleet_cache.json`).
enum AIFleetConfig {
  static var configURL: URL {
    if let override = ProcessInfo.processInfo.environment["BARISTA_AI_FLEET_CONFIG"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/barista/ai_fleet.json")
  }

  static var cacheURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".local/state/barista/ai_fleet_cache.json")
  }

  static func openConfigInEditor() {
    let url = configURL
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) {
      try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let example = exampleConfigURL, let data = try? Data(contentsOf: example) {
        try? data.write(to: url, options: .atomic)
      } else {
        let fallback = """
        {
          "local": {
            "label": "Local Workstation",
            "short_label": "Local",
            "vlm_endpoint": "http://127.0.0.1:1234/v1",
            "vlm_label": "Local Vision Server"
          },
          "remote_nodes": []
        }
        """
        try? Data(fallback.utf8).write(to: url, options: .atomic)
      }
    }
    NSWorkspace.shared.open(url)
  }

  private static var exampleConfigURL: URL? {
    let env = ProcessInfo.processInfo.environment
    var candidates: [String] = []
    if let root = env["BARISTA_ROOT"], !root.isEmpty {
      candidates.append(root + "/config/ai_fleet.example.json")
    }
    candidates.append(NSHomeDirectory() + "/src/lab/barista/config/ai_fleet.example.json")
    candidates.append(NSHomeDirectory() + "/.config/sketchybar/config/ai_fleet.example.json")
    return candidates.first { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
  }

  private struct CachePayload: Decodable {
    let updated_at: Double?
    let nodes: [EnhanceNodeInfo]
  }

  static func loadCachedNodes() -> [EnhanceNodeInfo] {
    guard let data = try? Data(contentsOf: cacheURL),
          let payload = try? JSONDecoder().decode(CachePayload.self, from: data)
    else { return [] }
    return payload.nodes
  }
}

struct EnhanceNodeInfo: Decodable, Identifiable, Equatable {
  let id: String
  let label: String
  let shortLabel: String
  let reachable: Bool
  let gpu: String
  let vramTotalMB: Int
  let vramFreeMB: Int
  let cuda: Bool
  let spandrel: Bool
  let diffusers: Bool
  let models: [String]
  let genImageModels: [String]
  let genVideoModels: [String]
  let vlmModels: [String]
  let error: String?

  enum CodingKeys: String, CodingKey {
    case id, label, reachable, gpu, cuda, spandrel, diffusers, models, error
    case shortLabel = "short_label"
    case vramTotalMB = "vram_total_mb"
    case vramFreeMB = "vram_free_mb"
    case genImageModels = "gen_image_models"
    case genVideoModels = "gen_video_models"
    case vlmModels = "vlm_models"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decode(String.self, forKey: .id)) ?? "unknown"
    label = (try? c.decode(String.self, forKey: .label)) ?? id
    shortLabel = (try? c.decode(String.self, forKey: .shortLabel)) ?? (id == "local" ? "Local" : label)
    reachable = (try? c.decode(Bool.self, forKey: .reachable)) ?? false
    gpu = (try? c.decode(String.self, forKey: .gpu)) ?? ""
    vramTotalMB = (try? c.decode(Int.self, forKey: .vramTotalMB)) ?? 0
    vramFreeMB = (try? c.decode(Int.self, forKey: .vramFreeMB)) ?? 0
    cuda = (try? c.decode(Bool.self, forKey: .cuda)) ?? false
    spandrel = (try? c.decode(Bool.self, forKey: .spandrel)) ?? false
    diffusers = (try? c.decode(Bool.self, forKey: .diffusers)) ?? false
    models = (try? c.decode([String].self, forKey: .models)) ?? []
    genImageModels = (try? c.decode([String].self, forKey: .genImageModels)) ?? []
    genVideoModels = (try? c.decode([String].self, forKey: .genVideoModels)) ?? []
    vlmModels = (try? c.decode([String].self, forKey: .vlmModels)) ?? []
    error = try? c.decodeIfPresent(String.self, forKey: .error)
  }

  var isNeuralReady: Bool { reachable && cuda && spandrel && !models.isEmpty }
  var isImageGenReady: Bool { reachable && cuda && diffusers && !genImageModels.isEmpty }
  var isVideoGenReady: Bool { reachable && cuda && diffusers && !genVideoModels.isEmpty }
  var vramBadge: String {
    guard vramTotalMB > 0 else { return "" }
    return String(format: "%.1f/%.0f GB", Double(vramFreeMB) / 1024.0, Double(vramTotalMB) / 1024.0)
  }
}

struct EnhanceAnalysis: Decodable, Equatable {
  let width: Int
  let height: Int
  let sharpness: Double
  let noise: Double
  let blockiness: Double
  let contrast: Double
  let preset: String
  let scale: Int
  let denoise: Double
  let sharpen: Double
  let deartifact: Double
  let diagnosis: String
  let vlmPrompt: String
  let vlmSource: String

  enum CodingKeys: String, CodingKey {
    case width, height, sharpness, noise, blockiness, contrast, preset, scale, denoise, sharpen, deartifact, diagnosis
    case vlmPrompt = "vlm_prompt"
    case vlmSource = "vlm_source"
  }
}

/// Shared staging queue so Barista Files selections, Barista View tiles, and
/// AI Media Lab gallery items can build ordered multi-clip timelines & batches.
final class AIMediaStudioQueue: ObservableObject {
  static let shared = AIMediaStudioQueue()
  @Published var stagedURLs: [URL] = []
  @Published var clipMeta: [String: SequenceClipMeta] = [:]

  private init() {}

  func meta(for url: URL) -> SequenceClipMeta {
    clipMeta[url.standardizedFileURL.path] ?? SequenceClipMeta()
  }

  func updateMeta(for url: URL, _ change: (inout SequenceClipMeta) -> Void) {
    let key = url.standardizedFileURL.path
    var m = clipMeta[key] ?? SequenceClipMeta()
    change(&m)
    clipMeta[key] = m
  }

  func serializedClipMeta(for urls: [URL]) -> [String: [String: Any]] {
    var out: [String: [String: Any]] = [:]
    for u in urls {
      let key = u.standardizedFileURL.path
      guard let m = clipMeta[key] else { continue }
      var d: [String: Any] = ["role": m.role.rawValue]
      if let s = m.trimStart { d["trimStart"] = s }
      if let e = m.trimEnd { d["trimEnd"] = e }
      if !m.bridgePrompt.isEmpty { d["bridgePrompt"] = m.bridgePrompt }
      out[key] = d
    }
    return out
  }

  func stage(_ urls: [URL]) {
    var seen = Set(stagedURLs.map { $0.standardizedFileURL.path })
    for url in urls {
      let std = url.standardizedFileURL
      if ViewerKind.of(std)?.isMedia == true, seen.insert(std.path).inserted {
        stagedURLs.append(std)
      }
    }
  }

  func replace(with urls: [URL]) {
    var result: [URL] = []
    var seen = Set<String>()
    for url in urls {
      let std = url.standardizedFileURL
      if ViewerKind.of(std)?.isMedia == true, seen.insert(std.path).inserted {
        result.append(std)
      }
    }
    stagedURLs = result
  }

  func moveUp(_ url: URL) {
    let target = url.standardizedFileURL.path
    guard let idx = stagedURLs.firstIndex(where: { $0.standardizedFileURL.path == target }), idx > 0 else { return }
    stagedURLs.swapAt(idx, idx - 1)
  }

  func moveDown(_ url: URL) {
    let target = url.standardizedFileURL.path
    guard let idx = stagedURLs.firstIndex(where: { $0.standardizedFileURL.path == target }), idx + 1 < stagedURLs.count else { return }
    stagedURLs.swapAt(idx, idx + 1)
  }

  func contains(_ url: URL) -> Bool {
    let target = url.standardizedFileURL.path
    return stagedURLs.contains { $0.standardizedFileURL.path == target }
  }

  func clear() { stagedURLs = [] }
  func remove(_ url: URL) { stagedURLs.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path } }
}

/// Non-blocking queued render task inside AI Media Lab so users can queue multiple
/// image/video/enhance jobs back-to-back without waiting for the GPU to finish.
struct StudioRenderJob: Identifiable, Equatable {
  enum Kind: String {
    case enhance = "Enhance"
    case genImage = "Image"
    case genVideo = "Video"
  }

  enum Status: String {
    case queued = "Queued"
    case running = "Running"
    case completed = "Done"
    case failed = "Failed"
    case cancelled = "Cancelled"
  }

  let id: String = UUID().uuidString
  let kind: Kind
  let title: String
  let subtitle: String
  let projectID: String?
  let subjectPackID: String
  let autoVerifyIdentity: Bool
  let arguments: [String]
  let outputURL: URL
  let createdAt: Date = Date()

  var status: Status = .queued
  var progress: Double = 0
  var stage: String = "Queued"
  var detail: String = ""
  var engine: String = ""
  var error: String? = nil
}

/// Manages local & distributed GPU AI upscaling, restoration, text-to-image,
/// image-to-image (with Hi-Res Fix), video generation, batch processing,
/// Vision AI analysis, and loupe comparison.
final class MediaEnhanceModel: ObservableObject {
  enum StudioTab: String, CaseIterable, Identifiable {
    case enhance, genImage, genVideo, subjects, library
    var id: String { rawValue }
    var title: String {
      switch self {
      case .enhance: return "Enhance"
      case .genImage: return "Create Img"
      case .genVideo: return "→ Video"
      case .subjects: return "Subjects"
      case .library: return "Library"
      }
    }
  }

  enum CompareMode: String, CaseIterable, Identifiable {
    case split, sideBySide, holdBefore
    var id: String { rawValue }
    var title: String {
      switch self {
      case .split: return "Split"
      case .sideBySide: return "Side by Side"
      case .holdBefore: return "Hold Before"
      }
    }
  }

  static let portraitPoseChips = [
    "candid 3/4 portrait, relaxed natural expression, soft window daylight, 85mm f/1.8 lens",
    "over-the-shoulder glance back toward camera, warm natural daylight, shallow depth of field",
    "close-up headshot, chin resting lightly on hand, natural skin texture, clean indoor light",
    "quiet side profile looking slightly off-camera, soft natural backlight, editorial portrait",
  ]

  static let fullBodyPoseChips = [
    "full-body relaxed standing pose, weight shifted to one hip, hands in pockets, natural daylight, 50mm lens",
    "full-body candid mid-stride walk along a quiet city sidewalk, natural posture, soft afternoon light",
    "full-body leaning casually against a textured wall or railing, crossed ankles, overcast outdoor light",
    "full-body three-quarter stance turning slightly toward camera, relaxed arms and natural hands, editorial photo",
  ]

  static let lifestylePoseChips = [
    "seated casually on stone steps, elbows resting lightly on knees, candid natural daylight, 35mm documentary",
    "relaxed seated three-quarter pose at a cafe table by a window, warm morning light",
    "lounging naturally on a sofa in soft ambient room light, candid lifestyle photograph",
  ]

  static let lightingLensChips = [
    "natural window daylight, soft shadows, true-to-life skin pores, 85mm prime lens",
    "soft overcast outdoor lighting, clean neutral colors, 50mm editorial photography",
    "warm late-afternoon golden sunlight, candid 35mm film photography, natural depth of field",
    "clean soft studio key light, subtle rim light, sharp focus on eyes",
  ]

  static let styleChips = portraitPoseChips + fullBodyPoseChips

  @Published var studioTab: StudioTab = .enhance
  /// `"auto"`, `"local"`, or any remote node `id` from `~/.config/barista/ai_fleet.json`.
  @Published var selectedNodeID: String = "auto"
  @Published var preset: EnhancePreset = .photoClarity
  @Published var look: EnhanceLook = .none
  @Published var scale: Int = 2
  @Published var model: EnhanceModelChoice = .auto
  @Published var tileSize: Int = 512
  @Published var outputFormat: OutputImageFormat = .auto
  @Published var blend: Double = 1.0
  @Published var denoise: Double = 0.25
  @Published var sharpen: Double = 0.35
  @Published var deartifact: Double = 0.0
  @Published var grain: Double = 0.0
  @Published var exposure: Double = 0.0
  @Published var vibrance: Double = 0.0
  @Published var shadows: Double = 0.0
  @Published var highlights: Double = 0.0
  @Published var toneBoost: Bool = false
  @Published var fpsMode: EnhanceVideoFPS = .original
  @Published var videoSpeed: Double = 1.0
  @Published var stabilize: Bool = false
  @Published var deinterlace: Bool = false
  @Published var videoCodec: EnhanceVideoCodec = .hevc
  @Published var saveToStudioLibrary: Bool = true

  // Generative Image / Video controls
  @Published var genPrompt: String = ""
  @Published var genNegativePrompt: String = "blurry, low quality, artifacts, watermark"
  @Published var genModelChoice: String = "auto"
  @Published var genStrength: Double = 0.55
  @Published var genSteps: Int = 20
  @Published var genGuidance: Double = 7.0
  @Published var genSeedText: String = ""
  @Published var genAspect: GenAspectChoice = .square
  @Published var genBatchCount: Int = 1
  /// Chains neural super-resolution right after image generation (`1` = off, `2` = 2×, `4` = 4×).
  @Published var genHiResScale: Int = 1
  @Published var videoGenMode: VideoGenMode = .auto
  @Published var genVideoModelChoice: String = "auto"
  @Published var genEndFrameURL: URL? = nil
  @Published var genVideoHiResFinish: Bool = false
  @Published var genVideoPreserveAudio: Bool = true
  @Published var bridgeStyle: BridgeStyle = .neural
  @Published var bridgeDuration: Double = 2.5
  @Published var contextStrategy: MultiContextStrategy = .fusionSynthesis
  @Published var activeRecipeID: String? = nil
  @Published var autoDetectEnabled: Bool = true
  @Published private(set) var autoDetectSummary: String = ""
  @Published private(set) var detectedMediaBadge: String = ""
  @Published var spotSelectionMode: Bool = false
  @Published var activeSubjectPackID: String = ""
  @Published var activeLoRAWeight: Double = 0.85
  @Published var identityDetailPass: Bool = true
  @Published var twoStageKeyframeVideo: Bool = true
  @Published var autoVerifyIdentity: Bool = true
  @Published var activeSpot: SpotRegion? = nil
  @Published var cameraMotion: CameraMotionStyle = .zoomIn
  @Published var videoMotionEnergy: VideoMotionEnergy = .dynamic
  @Published var neuralCameraMove: NeuralCameraMove = .auto
  @Published var videoSubjectAction: VideoSubjectAction = .auto
  @Published var genDuration: Double = 4.0
  @Published var genFPS: Int = 24

  @Published private(set) var nodes: [EnhanceNodeInfo] = []
  @Published private(set) var probingNodes = false
  @Published private(set) var analysis: EnhanceAnalysis?
  @Published private(set) var isRunning = false
  @Published private(set) var progress: Double = 0
  @Published private(set) var stage: String = ""
  @Published private(set) var detail: String = ""
  @Published private(set) var errorMessage: String?
  @Published private(set) var lastEngine: String?
  @Published private(set) var lastSeed: Int?
  @Published private(set) var renderQueue: [StudioRenderJob] = []

  var activeQueueCount: Int {
    renderQueue.filter { $0.status == .queued || $0.status == .running }.count
  }

  static func friendlyModelLabel(_ raw: String) -> String {
    let base = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
    let low = base.lowercased()
    if low.contains("sdxl-base") { return "SDXL Base 1.0 · Best LoRA & Anatomy" }
    if low.contains("flux") && low.contains("dev") { return "Flux.1-dev · Peak Fidelity" }
    if low.contains("flux") && low.contains("schnell") { return "Flux.1-schnell · Fast 4-Step" }
    if low.contains("ssd-1b") { return "SSD-1B · Fast Mid-Res" }
    if low.contains("sdxl-turbo") { return "SDXL-Turbo · 4-Step Draft" }
    if low.contains("wan2.2") { return "Wan 2.2 TI2V-5B · Best I2V Motion" }
    if low.contains("wan2.1") && low.contains("flf") { return "Wan 2.1 FLF2V · First→Last Bridge" }
    if low.contains("wan") { return "\(base) · Neural Video" }
    if low.contains("ltx") { return "LTX-Video · Best V2V & Bridges" }
    return base
  }

  @Published var previewBefore: NSImage?
  @Published var previewAfter: NSImage?
  @Published var splitFraction: CGFloat = 0.5
  @Published var compareMode: CompareMode = .split
  @Published var compareZoom: CGFloat = 1.0

  private var activeProcess: Process?
  private var activePreviewDir: URL?
  private var batchCancelled = false

  init() {
    // Instant 0ms UI hydration from local probe cache; live probe refreshes asynchronously.
    let cached = AIFleetConfig.loadCachedNodes()
    if !cached.isEmpty {
      nodes = cached
    }
  }

  deinit {
    cancel()
    cleanupPreviewDir()
  }

  /// Dynamic picker options derived from `~/.config/barista/ai_fleet.json`.
  var nodeChoices: [(id: String, title: String)] {
    var result: [(id: String, title: String)] = [("auto", "Auto")]
    if nodes.isEmpty {
      result.append(("local", "Local"))
    } else {
      for n in nodes {
        result.append((n.id, n.shortLabel))
      }
    }
    return result
  }

  /// All available generative image model names detected on reachable nodes.
  var availableGenImageModels: [String] {
    var names: [String] = []
    for n in nodes where n.id != "local" && n.reachable {
      for path in n.genImageModels {
        let name = URL(fileURLWithPath: path.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        if !names.contains(name) { names.append(name) }
      }
    }
    return names
  }

  /// All available generative video model names detected on reachable nodes (LTX-Video, Wan 2.2, etc.).
  var availableGenVideoModels: [String] {
    var names: [String] = []
    for n in nodes where n.id != "local" && n.reachable {
      for path in n.genVideoModels {
        let name = URL(fileURLWithPath: path.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        if !names.contains(name) { names.append(name) }
      }
    }
    return names
  }

  static var scriptURL: URL? {
    let env = ProcessInfo.processInfo.environment
    var candidates: [String] = []
    if let root = env["BARISTA_ROOT"], !root.isEmpty {
      candidates.append(root + "/scripts/barista_ai_enhance.py")
    }
    candidates.append(NSHomeDirectory() + "/src/lab/barista/scripts/barista_ai_enhance.py")
    candidates.append(NSHomeDirectory() + "/.config/sketchybar/scripts/barista_ai_enhance.py")
    for path in candidates where FileManager.default.fileExists(atPath: path) {
      return URL(fileURLWithPath: path)
    }
    return nil
  }

  static var pythonBinary: String {
    ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
      .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "python3"
  }

  func apply(preset: EnhancePreset) {
    self.preset = preset
    exposure = 0; vibrance = 0; shadows = 0; highlights = 0; blend = 1.0; look = .none; videoSpeed = 1.0
    switch preset {
    case .photoClarity:
      scale = 2; model = .ultrasharp; denoise = 0.25; sharpen = 0.40; deartifact = 0.15; grain = 0.0; toneBoost = false
    case .ultra4x:
      scale = 4; model = .ultrasharp; denoise = 0.20; sharpen = 0.45; deartifact = 0.20; grain = 0.0; toneBoost = false
    case .anime:
      scale = 4; model = .realesrganAnime; denoise = 0.15; sharpen = 0.25; deartifact = 0.30; grain = 0.0; toneBoost = false
    case .pixelArt:
      scale = 4; model = .auto; denoise = 0.0; sharpen = 0.0; deartifact = 0.0; grain = 0.0; toneBoost = false
    case .lowLightDenoise:
      scale = 1; model = .realesrganPhoto; denoise = 0.72; sharpen = 0.30; deartifact = 0.35; grain = 0.08; toneBoost = true
      shadows = 0.25
    case .videoRestore:
      scale = 2; model = .realesrganPhoto; denoise = 0.35; sharpen = 0.40; deartifact = 0.35; grain = 0.0; toneBoost = false
      deinterlace = false; stabilize = false; fpsMode = .original
    }
  }

  func clearPreview() {
    previewBefore = nil
    previewAfter = nil
    compareZoom = 1.0
    cleanupPreviewDir()
  }

  private func cleanupPreviewDir() {
    if let dir = activePreviewDir {
      try? FileManager.default.removeItem(at: dir)
      activePreviewDir = nil
    }
  }

  func cancel() {
    batchCancelled = true
    if let proc = activeProcess, proc.isRunning {
      proc.terminate()
    }
    activeProcess = nil
    isRunning = false
    if let idx = renderQueue.firstIndex(where: { $0.status == .running }) {
      renderQueue[idx].status = .cancelled
      renderQueue[idx].stage = "Cancelled"
    }
    stage = "Cancelled"
    detail = ""
    pumpRenderQueue()
  }

  // MARK: - Non-Blocking Render Queue

  func enqueueEnhance(sources: [URL], projectID: String? = nil) {
    guard !sources.isEmpty else { return }
    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    for source in sources {
      let isVideo = ViewerKind.of(source) == .video
      let outExt = resolvedOutputExtension(for: source, isVideo: isVideo)
      let dest = Self.studioOutputURL(for: source, tag: scale > 1 ? "enhanced \(scale)x" : "enhanced", ext: outExt, in: folder)
      let cfg = configJSONDict(previewTime: 0, recordLibrary: true)
      guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
            let cfgString = String(data: cfgData, encoding: .utf8) else { continue }
      let command = isVideo ? "enhance-video" : "enhance-image"
      let job = StudioRenderJob(
        kind: .enhance,
        title: "\(preset.title) · \(source.lastPathComponent)",
        subtitle: scale > 1 ? "\(scale)× upscale" : "1× restore",
        projectID: projectID,
        subjectPackID: "",
        autoVerifyIdentity: false,
        arguments: [command, "--input", source.path, "--output", dest.path, "--config", cfgString],
        outputURL: dest
      )
      renderQueue.insert(job, at: 0)
    }
    trimRenderQueue()
    pumpRenderQueue()
  }

  func enqueueGenerateImage(from source: URL?, previewTime: Double = 0, batchCount: Int = 1, projectID: String? = nil) {
    let count = max(1, min(4, batchCount))
    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    let ext = outputFormat == .auto ? "png" : outputFormat.rawValue
    let baseSeed = Int(genSeedText.trimmingCharacters(in: .whitespacesAndNewlines))
    let promptSnippet = genPrompt.trimmingCharacters(in: .whitespacesAndNewlines)

    for idx in 0..<count {
      let seedForRun: Int? = baseSeed.map { $0 + idx }
      let stemSource = source ?? folder.appendingPathComponent("prompt-\(Int(Date().timeIntervalSince1970))-\(idx)")
      let destination = Self.studioOutputURL(for: stemSource, tag: source == nil ? "ai-txt2img" : "ai-img2img", ext: ext, in: folder)
      let cfg = genImageConfigDict(previewTime: previewTime, recordLibrary: true, seedOverride: seedForRun)
      guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
            let cfgString = String(data: cfgData, encoding: .utf8) else { continue }
      var args = ["generate-image", "--output", destination.path, "--config", cfgString]
      if let source { args += ["--input", source.path] }
      let jobTitle = promptSnippet.isEmpty
        ? (source == nil ? "Image (\(genAspect.title))" : "Remix · \(source!.lastPathComponent)")
        : String(promptSnippet.prefix(42))
      let job = StudioRenderJob(
        kind: .genImage,
        title: count > 1 ? "\(jobTitle) (\(idx + 1)/\(count))" : jobTitle,
        subtitle: "\(genAspect.pixelDimsLabel) · \(genSteps) steps\(genHiResScale > 1 ? " · \(genHiResScale)× Hi-Res" : "")",
        projectID: projectID,
        subjectPackID: activeSubjectPackID,
        autoVerifyIdentity: autoVerifyIdentity,
        arguments: args,
        outputURL: destination
      )
      renderQueue.insert(job, at: 0)
    }
    trimRenderQueue()
    pumpRenderQueue()
  }

  func enqueueGenerateVideo(from source: URL, additionalInputs: [URL] = [], previewTime: Double = 0, projectID: String? = nil) {
    let allInputs: [URL] = {
      var list = [source.standardizedFileURL]
      var seen = Set([source.standardizedFileURL.path])
      for u in additionalInputs {
        let std = u.standardizedFileURL
        if seen.insert(std.path).inserted { list.append(std) }
      }
      return list
    }()
    // If mode is Auto Best, dynamically resolve exact mode/strategy/2-stage/energy from prompt & inputs!
    var cfg = genVideoConfigDict(inputs: allInputs, previewTime: previewTime, recordLibrary: true)
    var effectiveMode = videoGenMode
    if videoGenMode == .auto {
      let plan = WorkflowIntentPlan.infer(
        prompt: genPrompt,
        sources: allInputs,
        explicitEndFrame: genEndFrameURL,
        hasTrainedImageLoRA: false,
        hasTrainedVideoLoRA: false
      )
      effectiveMode = plan.resolvedMode
      cfg["mode"] = plan.resolvedMode.rawValue
      if let strat = plan.resolvedStrategy { cfg["context_strategy"] = strat.rawValue }
      cfg["two_stage_keyframe"] = plan.resolvedTwoStage
      if let endU = plan.endFrameURL { cfg["end_frame"] = endU.path }
      if let eng = plan.inferredEnergy { cfg["motion_energy"] = eng.rawValue }
      if let asp = plan.inferredAspect { cfg["aspect"] = asp.rawValue }
    }
    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    let tag = effectiveMode == .stitchBridge ? "ai-stitch" : (effectiveMode == .multiContextGen ? "ai-fusion" : "ai-video")
    let destination = Self.studioOutputURL(for: source, tag: tag, ext: "mp4", in: folder)
    guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
          let cfgString = String(data: cfgData, encoding: .utf8) else { return }
    let promptSnippet = genPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let jobTitle = promptSnippet.isEmpty
      ? "\(effectiveMode.shortTitle) · \(source.lastPathComponent)"
      : "\(effectiveMode.shortTitle): \(String(promptSnippet.prefix(34)))"
    let job = StudioRenderJob(
      kind: .genVideo,
      title: jobTitle,
      subtitle: String(format: "%.1fs @ %dfps · %@", genDuration, genFPS, videoMotionEnergy.title),
      projectID: projectID,
      subjectPackID: activeSubjectPackID,
      autoVerifyIdentity: autoVerifyIdentity,
      arguments: ["generate-video", "--input", source.path, "--output", destination.path, "--config", cfgString],
      outputURL: destination
    )
    renderQueue.insert(job, at: 0)
    trimRenderQueue()
    pumpRenderQueue()
  }

  func removeQueuedJob(id: String) {
    renderQueue.removeAll { $0.id == id && $0.status != .running }
  }

  func retryJob(id: String) {
    guard let idx = renderQueue.firstIndex(where: { $0.id == id }),
          renderQueue[idx].status == .failed || renderQueue[idx].status == .cancelled else { return }
    renderQueue[idx].status = .queued
    renderQueue[idx].progress = 0
    renderQueue[idx].stage = "Queued (Retry)"
    renderQueue[idx].error = nil
    pumpRenderQueue()
  }

  func clearFinishedJobs() {
    renderQueue.removeAll { $0.status == .completed || $0.status == .failed || $0.status == .cancelled }
  }

  private func trimRenderQueue() {
    if renderQueue.count > 40 {
      let active = renderQueue.filter { $0.status == .queued || $0.status == .running }
      let finished = renderQueue.filter { $0.status != .queued && $0.status != .running }.prefix(max(0, 40 - active.count))
      renderQueue = active + finished
    }
  }

  private func pumpRenderQueue() {
    guard !isRunning, let script = Self.scriptURL else { return }
    guard let nextIdx = renderQueue.lastIndex(where: { $0.status == .queued }) else { return }
    let jobID = renderQueue[nextIdx].id
    let job = renderQueue[nextIdx]

    renderQueue[nextIdx].status = .running
    renderQueue[nextIdx].progress = 0.04
    renderQueue[nextIdx].stage = "Starting…"
    isRunning = true
    progress = 0.04
    stage = job.title
    detail = job.subtitle
    errorMessage = nil

    runPython(script: script, arguments: job.arguments) { [weak self] line in
      guard let self else { return }
      self.handleStreamLine(line)
      guard let data = line.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["type"] as? String else { return }
      DispatchQueue.main.async {
        guard let idx = self.renderQueue.firstIndex(where: { $0.id == jobID }) else { return }
        switch type {
        case "progress":
          if let p = obj["progress"] as? Double { self.renderQueue[idx].progress = p }
          if let s = obj["stage"] as? String { self.renderQueue[idx].stage = s }
          if let d = obj["detail"] as? String { self.renderQueue[idx].detail = d }
        case "result":
          if let eng = obj["engine"] as? String { self.renderQueue[idx].engine = eng }
          self.renderQueue[idx].progress = 1.0
        case "error":
          self.renderQueue[idx].error = obj["message"] as? String
        default:
          break
        }
      }
    } onFinish: { [weak self] code, stderr in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        if let idx = self.renderQueue.firstIndex(where: { $0.id == jobID }) {
          if self.renderQueue[idx].status == .cancelled {
            // already marked cancelled
          } else if code == 0, FileManager.default.fileExists(atPath: job.outputURL.path) {
            self.renderQueue[idx].status = .completed
            self.renderQueue[idx].progress = 1.0
            self.renderQueue[idx].stage = "Complete"
            AIMediaLibraryStore.shared.refresh()
            let hasMoreQueued = self.renderQueue.contains(where: { $0.status == .queued })
            if !hasMoreQueued {
              _ = ViewerController.shared.open(job.outputURL)
            }
          } else {
            let msg = self.renderQueue[idx].error ?? (stderr.isEmpty ? "Render failed (exit \(code))" : stderr)
            self.renderQueue[idx].status = .failed
            self.renderQueue[idx].stage = "Failed"
            self.renderQueue[idx].error = msg
            self.errorMessage = msg
          }
        }
        self.pumpRenderQueue()
      }
    }
  }

  func probeNodes() {
    guard !probingNodes, let script = Self.scriptURL else { return }
    probingNodes = true
    runPython(script: script, arguments: ["probe-nodes"], trackActive: false) { [weak self] line in
      guard let data = line.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            obj["type"] as? String == "nodes",
            let nodesRaw = obj["nodes"],
            let nodesData = try? JSONSerialization.data(withJSONObject: nodesRaw),
            let decoded = try? JSONDecoder().decode([EnhanceNodeInfo].self, from: nodesData)
      else { return }
      DispatchQueue.main.async {
        self?.nodes = decoded
        self?.probingNodes = false
      }
    } onFinish: { [weak self] _, _ in
      DispatchQueue.main.async { self?.probingNodes = false }
    }
  }

  func analyze(_ media: MediaState) {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.2
    stage = "Analyzing with Vision AI…"
    detail = media.url.lastPathComponent
    errorMessage = nil
    let ts = media.isVideo ? max(0, media.player?.currentTime().seconds ?? 0) : 0
    var args = ["analyze", "--input", media.url.path]
    if ts.isFinite && ts > 0 { args += ["--timestamp", String(format: "%.3f", ts)] }

    runPython(script: script, arguments: args) { [weak self] line in
      guard let data = line.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["type"] as? String else { return }
      if type == "analysis", let parsed = try? JSONDecoder().decode(EnhanceAnalysis.self, from: data) {
        DispatchQueue.main.async {
          guard let self else { return }
          self.analysis = parsed
          if let p = EnhancePreset(rawValue: parsed.preset) { self.preset = p }
          self.scale = parsed.scale
          self.denoise = parsed.denoise
          self.sharpen = parsed.sharpen
          self.deartifact = parsed.deartifact
          if !parsed.vlmPrompt.isEmpty && self.genPrompt.isEmpty {
            self.genPrompt = parsed.vlmPrompt
          }
        }
      } else if type == "error", let msg = obj["message"] as? String {
        DispatchQueue.main.async { self?.errorMessage = msg }
      }
    } onFinish: { [weak self] _, _ in
      DispatchQueue.main.async {
        self?.isRunning = false
        self?.progress = 1
        self?.stage = "Analysis Ready"
      }
    }
  }

  func setupNode(_ nodeID: String) {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.05
    stage = "Provisioning \(nodeID)…"
    detail = "Installing Spandrel & SOTA upscale weights"
    errorMessage = nil
    runPython(script: script, arguments: ["setup-node", "--node", nodeID]) { [weak self] line in
      self?.handleStreamLine(line)
    } onFinish: { [weak self] code, err in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        if code != 0 && self.errorMessage == nil {
          self.errorMessage = err.isEmpty ? "Setup failed (exit \(code))" : err
        }
        self.probeNodes()
      }
    }
  }

  func setupGenModels(nodeID: String, pack: String = "ltx_video") {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.05
    stage = "Installing \(pack) on \(nodeID)…"
    detail = "Downloading open generative weights"
    errorMessage = nil
    runPython(script: script, arguments: ["setup-gen-models", "--node", nodeID, "--pack", pack]) { [weak self] line in
      self?.handleStreamLine(line)
    } onFinish: { [weak self] code, err in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        if code != 0 && self.errorMessage == nil {
          self.errorMessage = err.isEmpty ? "Model setup failed (exit \(code))" : err
        }
        self.probeNodes()
      }
    }
  }

  func previewSplit(for media: MediaState) {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.08
    stage = studioTab == .genImage ? "Generating Preview…" : "Generating Enhanced Preview…"
    detail = media.isVideo ? "Processing current video frame" : media.url.lastPathComponent
    errorMessage = nil
    cleanupPreviewDir()

    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("barista-enhance-prev-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    activePreviewDir = tmp

    let outFile = tmp.appendingPathComponent("after.png")
    let ts = media.isVideo ? max(0, media.player?.currentTime().seconds ?? 0) : 0
    let isGenPreview = studioTab == .genImage
    var cfg = isGenPreview ? genImageConfigDict(previewTime: ts.isFinite ? ts : 0, recordLibrary: false, seedOverride: nil)
                           : configJSONDict(previewTime: ts.isFinite ? ts : 0, recordLibrary: false)
    if media.isVideo { cfg["preview_time"] = ts.isFinite ? ts : 0 }
    guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
          let cfgString = String(data: cfgData, encoding: .utf8) else {
      isRunning = false
      return
    }

    let sourceURL = media.url
    let isVideo = media.isVideo
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let beforeImg: NSImage?
      if isVideo {
        beforeImg = VideoFormatBridge.shared.posterImage(for: sourceURL, maxPixels: 2048, at: ts.isFinite ? ts : 0)
      } else {
        beforeImg = NSImage(contentsOf: sourceURL)
      }
      DispatchQueue.main.async {
        self?.previewBefore = beforeImg
      }
    }

    let command = isGenPreview ? "generate-image" : "enhance-image"
    runPython(script: script, arguments: [
      command, "--input", media.url.path, "--output", outFile.path, "--config", cfgString,
    ]) { [weak self] line in
      self?.handleStreamLine(line)
    } onFinish: { [weak self] code, err in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        if code == 0, let after = NSImage(contentsOf: outFile) {
          self.previewAfter = after
          self.splitFraction = 0.5
          self.compareZoom = 1.0
          self.progress = 1
          self.stage = "Before / After Ready"
        } else if self.errorMessage == nil {
          self.errorMessage = err.isEmpty ? "Preview failed (exit \(code))" : err
        }
      }
    }
  }

  func render(media: MediaState, replacing: Bool) {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.05
    stage = media.isVideo ? "Rendering Enhanced Video…" : "Rendering Enhanced Image…"
    detail = media.url.lastPathComponent
    errorMessage = nil

    let isVideo = media.isVideo
    let outExt = resolvedOutputExtension(for: media.url, isVideo: isVideo)
    let destination: URL
    var scratchDir: URL?
    if replacing {
      do {
        scratchDir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: media.url, create: true)
      } catch {
        isRunning = false
        errorMessage = error.localizedDescription
        return
      }
      destination = MediaEdit.output(for: media.url, ext: outExt, in: scratchDir)
    } else if saveToStudioLibrary {
      let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
      destination = Self.studioOutputURL(for: media.url, tag: scale > 1 ? "enhanced \(scale)x" : "enhanced", ext: outExt, in: folder)
    } else {
      destination = Self.enhancedCopyURL(for: media.url, scale: scale, ext: outExt)
    }

    let cfg = configJSONDict(previewTime: 0, recordLibrary: true)
    guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
          let cfgString = String(data: cfgData, encoding: .utf8) else {
      isRunning = false
      return
    }
    let command = isVideo ? "enhance-video" : "enhance-image"
    let originalURL = media.url

    runPython(script: script, arguments: [
      command, "--input", originalURL.path, "--output", destination.path, "--config", cfgString,
    ]) { [weak self] line in
      self?.handleStreamLine(line)
    } onFinish: { [weak self] code, err in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        defer { if let scratchDir { try? FileManager.default.removeItem(at: scratchDir) } }
        guard code == 0, FileManager.default.fileExists(atPath: destination.path) else {
          if self.errorMessage == nil {
            self.errorMessage = err.isEmpty ? "Render failed (exit \(code))" : err
          }
          return
        }
        do {
          let finalURL = replacing ? try MediaEdit.replace(originalURL, with: destination) : destination
          self.clearPreview()
          AIMediaLibraryStore.shared.refresh()
          media.show(finalURL)
          let engineNote = self.lastEngine.map { " (\($0))" } ?? ""
          media.show(status: "Enhanced \(finalURL.lastPathComponent)\(engineNote)")
        } catch {
          self.errorMessage = "Saved output but couldn't replace original: \(error.localizedDescription)"
        }
      }
    }
  }

  /// Runs a sequential batch of enhance jobs across multiple selected media files.
  func enhanceBatch(sources: [URL], onDone: @escaping ([URL]) -> Void) {
    guard !isRunning, !sources.isEmpty, let script = Self.scriptURL else { return }
    batchCancelled = false
    isRunning = true
    errorMessage = nil
    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    var results: [URL] = []

    func runNext(_ index: Int) {
      if batchCancelled || index >= sources.count {
        DispatchQueue.main.async {
          self.isRunning = false
          self.progress = 1.0
          self.stage = self.batchCancelled ? "Batch Cancelled" : "Batch Complete (\(results.count)/\(sources.count))"
          AIMediaLibraryStore.shared.refresh()
          if !results.isEmpty { onDone(results) }
        }
        return
      }
      let source = sources[index]
      let isVideo = ViewerKind.of(source) == .video
      let outExt = resolvedOutputExtension(for: source, isVideo: isVideo)
      let dest = Self.studioOutputURL(for: source, tag: scale > 1 ? "enhanced \(scale)x" : "enhanced", ext: outExt, in: folder)
      let cfg = configJSONDict(previewTime: 0, recordLibrary: true)
      guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
            let cfgString = String(data: cfgData, encoding: .utf8) else {
        runNext(index + 1)
        return
      }
      DispatchQueue.main.async {
        self.stage = "Batch \(index + 1) / \(sources.count)"
        self.detail = source.lastPathComponent
        self.progress = Double(index) / Double(max(sources.count, 1))
      }
      let command = isVideo ? "enhance-video" : "enhance-image"
      runPython(script: script, arguments: [command, "--input", source.path, "--output", dest.path, "--config", cfgString]) { [weak self] line in
        self?.handleStreamLine(line)
      } onFinish: { [weak self] code, _ in
        if code == 0, FileManager.default.fileExists(atPath: dest.path) {
          results.append(dest)
        }
        DispatchQueue.main.async {
          guard self != nil else { return }
          runNext(index + 1)
        }
      }
    }
    runNext(0)
  }

  /// Generates 1..N images either from `source` (Img2Img) or from scratch (Text-to-Image when `source == nil`).
  func generateImage(from source: URL?, previewTime: Double = 0, batchCount: Int = 1, onDone: @escaping ([URL]) -> Void) {
    guard !isRunning, let script = Self.scriptURL else { return }
    let count = max(1, min(4, batchCount))
    batchCancelled = false
    isRunning = true
    progress = 0.05
    stage = source == nil ? "Generating from Prompt…" : "Generating from Source…"
    detail = source?.lastPathComponent ?? genAspect.title
    errorMessage = nil

    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    let ext = outputFormat == .auto ? "png" : outputFormat.rawValue
    let baseSeed = Int(genSeedText.trimmingCharacters(in: .whitespacesAndNewlines))
    var outputs: [URL] = []

    func runItem(_ idx: Int) {
      if batchCancelled || idx >= count {
        DispatchQueue.main.async {
          self.isRunning = false
          self.clearPreview()
          AIMediaLibraryStore.shared.refresh()
          if !outputs.isEmpty { onDone(outputs) }
        }
        return
      }
      let seedForRun: Int? = baseSeed.map { $0 + idx }
      let stemSource = source ?? folder.appendingPathComponent("prompt-\(Int(Date().timeIntervalSince1970))")
      let destination = Self.studioOutputURL(for: stemSource, tag: source == nil ? "ai-txt2img" : "ai-img2img", ext: ext, in: folder)
      let cfg = genImageConfigDict(previewTime: previewTime, recordLibrary: true, seedOverride: seedForRun)
      guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
            let cfgString = String(data: cfgData, encoding: .utf8) else {
        runItem(idx + 1)
        return
      }
      if count > 1 {
        DispatchQueue.main.async {
          self.stage = "Variation \(idx + 1) / \(count)"
        }
      }
      var args = ["generate-image", "--output", destination.path, "--config", cfgString]
      if let source { args += ["--input", source.path] }

      runPython(script: script, arguments: args) { [weak self] line in
        self?.handleStreamLine(line)
      } onFinish: { [weak self] code, err in
        DispatchQueue.main.async {
          guard let self else { return }
          if code == 0, FileManager.default.fileExists(atPath: destination.path) {
            outputs.append(destination)
          } else if self.errorMessage == nil {
            self.errorMessage = err.isEmpty ? "Generation failed (exit \(code))" : err
          }
          runItem(idx + 1)
        }
      }
    }
    runItem(0)
  }

  /// Applies a curated one-click AI Studio workflow recipe cleanly.
  func apply(recipe: AIStudioRecipe) {
    activeRecipeID = recipe.id
    studioTab = recipe.tab
    if let vm = recipe.videoMode { videoGenMode = vm }
    if let bs = recipe.bridgeStyle { bridgeStyle = bs }
    if let cs = recipe.contextStrategy { contextStrategy = cs }
    if let ep = recipe.enhancePreset { apply(preset: ep) }
    if let sc = recipe.scale {
      if recipe.tab == .genImage { genHiResScale = sc }
      else { scale = sc }
    }
    genVideoHiResFinish = recipe.hiResFinish
    if let fps = recipe.fps { genFPS = fps }
    if let st = recipe.strength { genStrength = st }
    if let lk = recipe.look { look = lk }
  }

  /// Smart Auto-Detect: inspects staged/selected sources off-thread and chooses optimal
  /// aspect ratio, scale, workflow mode, FPS, and best compute node automatically.
  func autoConfigure(for urls: [URL], respectCurrentTab: Bool = true) {
    guard !urls.isEmpty else {
      autoDetectSummary = ""
      detectedMediaBadge = ""
      return
    }
    let snapshotURLs = urls
    let currentTab = studioTab
    let currentVideoMode = videoGenMode
    let applyChanges = autoDetectEnabled
    let fleetNodes = nodes

    DispatchQueue.global(qos: .userInitiated).async {
      let videoCount = snapshotURLs.filter { ViewerKind.of($0) == .video }.count
      let imageCount = snapshotURLs.count - videoCount
      let first = snapshotURLs[0]
      let firstIsVideo = ViewerKind.of(first) == .video

      var w = 0
      var h = 0
      var fpsVal = 24
      if firstIsVideo {
        let asset = AVURLAsset(url: first)
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
          defer { sem.signal() }
          if let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first {
            if let nat = try? await track.load(.naturalSize),
               let xform = try? await track.load(.preferredTransform) {
              let sz = nat.applying(xform)
              w = Int(abs(sz.width).rounded())
              h = Int(abs(sz.height).rounded())
            }
            if let nominal = try? await track.load(.nominalFrameRate) {
              let r = Int(nominal.rounded())
              if r >= 16 && r <= 60 { fpsVal = r }
            }
          }
        }
        _ = sem.wait(timeout: .now() + 2.0)
      } else if let header = ImageHeader.read(first) {
        w = Int(header.pixels.width)
        h = Int(header.pixels.height)
      }

      let aspectChoice: GenAspectChoice = {
        guard w > 0 && h > 0 else { return .wide }
        let r = Double(w) / Double(h)
        if abs(r - 1.0) < 0.14 { return .square }
        if r >= 1.6 { return .wide }
        if r >= 1.42 { return .classic3x2 }
        if r > 1.14 { return .photo4x3 }
        if r <= 0.62 { return .portrait }
        return .vertical2x3
      }()

      let maxDim = max(w, h)
      let isPixelCandidate = !firstIsVideo && maxDim > 0 && maxDim <= 384 && ["png", "gif", "bmp", "webp"].contains(first.pathExtension.lowercased())

      let bestVideoGPU = fleetNodes.first(where: { $0.id != "local" && $0.isVideoGenReady })
      let bestImgGPU = fleetNodes.first(where: { $0.id != "local" && $0.isImageGenReady })
      let bestSRGPU = fleetNodes.first(where: { $0.id != "local" && $0.isNeuralReady })

      var badgeParts: [String] = []
      if snapshotURLs.count > 1 {
        if videoCount > 0 && imageCount > 0 {
          badgeParts.append("\(videoCount) vid + \(imageCount) img")
        } else if videoCount > 0 {
          badgeParts.append("\(videoCount) clips")
        } else {
          badgeParts.append("\(imageCount) images")
        }
      } else {
        badgeParts.append(firstIsVideo ? "Video" : (isPixelCandidate ? "Pixel Art" : "Photo"))
      }
      if w > 0 && h > 0 { badgeParts.append("\(w)×\(h) (\(aspectChoice.title))") }
      let badge = badgeParts.joined(separator: " · ")

      var summaryBits: [String] = [badge]
      DispatchQueue.main.async {
        self.detectedMediaBadge = badge
        if applyChanges {
          self.genAspect = aspectChoice
          if snapshotURLs.count >= 2 {
            // Multiple inputs -> prime multi-clip stitch or context synthesis automatically
            if !respectCurrentTab || currentTab == .genVideo {
              if !currentVideoMode.usesMultiSource {
                self.videoGenMode = videoCount >= 2 ? .stitchBridge : .multiContextGen
              }
              self.genFPS = min(30, max(16, fpsVal))
              self.genVideoPreserveAudio = videoCount > 0
              if let gpu = bestVideoGPU {
                summaryBits.append("GPU Neural \(self.videoGenMode.shortTitle) on \(gpu.shortLabel)")
              } else {
                summaryBits.append("\(self.videoGenMode.shortTitle) (Local / GPU hybrid)")
              }
            } else if currentTab == .enhance {
              self.scale = (maxDim > 0 && maxDim <= 900) ? 4 : 2
              summaryBits.append("Batch \(self.scale)× SR on \(bestSRGPU?.shortLabel ?? "Local")")
            } else {
              summaryBits.append("Source Remix on \(bestImgGPU?.shortLabel ?? "Local")")
            }
          } else {
            // Single input
            if isPixelCandidate {
              self.apply(preset: .pixelArt)
              summaryBits.append("Pixel Art Crisp \(self.scale)×")
            } else if firstIsVideo {
              if currentTab == .enhance {
                self.apply(preset: .videoRestore)
                self.scale = (maxDim > 0 && maxDim < 1920) ? 2 : 1
                summaryBits.append("Video Restore \(self.scale)×")
              } else if currentTab == .genVideo {
                if currentVideoMode == .auto || currentVideoMode.usesMultiSource {
                  self.videoGenMode = bestVideoGPU != nil ? .neuralV2V : .v2vRestyle
                }
                self.genFPS = min(30, max(16, fpsVal))
                summaryBits.append("\(self.videoGenMode.shortTitle) on \(bestVideoGPU?.shortLabel ?? "Local")")
              }
            } else {
              if currentTab == .enhance {
                self.scale = (maxDim > 0 && maxDim <= 900) ? 4 : ((maxDim > 0 && maxDim <= 1920) ? 2 : 1)
                summaryBits.append("Photo \(self.scale)× SR on \(bestSRGPU?.shortLabel ?? "Local")")
              } else if currentTab == .genVideo {
                if currentVideoMode == .auto || currentVideoMode.usesMultiSource || currentVideoMode == .neuralV2V {
                  self.videoGenMode = bestVideoGPU != nil ? .neuralI2V : .hybridRestyleMotion
                }
                summaryBits.append("\(self.videoGenMode.shortTitle) on \(bestVideoGPU?.shortLabel ?? bestImgGPU?.shortLabel ?? "Local")")
              } else {
                if let imgGPU = bestImgGPU {
                  let hasTurbo = imgGPU.genImageModels.contains { $0.lowercased().contains("turbo") }
                  if hasTurbo && self.genSteps > 12 { self.genSteps = 6 }
                  summaryBits.append("Img2Img (\(self.genSteps) steps) on \(imgGPU.shortLabel)")
                } else {
                  summaryBits.append("Local Style Relight")
                }
              }
            }
          }
        }
        self.autoDetectSummary = summaryBits.joined(separator: " · ")
      }
    }
  }

  /// Generates a new local AI video from `source` (plus optional `additionalInputs` for
  /// multi-clip stitch or multi-source context synthesis) and saves it to AI Studio.
  func generateVideo(from source: URL, additionalInputs: [URL] = [], previewTime: Double = 0, onDone: @escaping (URL) -> Void) {
    guard !isRunning, let script = Self.scriptURL else { return }
    isRunning = true
    progress = 0.05
    let allInputs: [URL] = {
      var list = [source.standardizedFileURL]
      var seen = Set([source.standardizedFileURL.path])
      for u in additionalInputs {
        let std = u.standardizedFileURL
        if seen.insert(std.path).inserted { list.append(std) }
      }
      return list
    }()
    stage = videoGenMode.usesMultiSource
      ? "\(videoGenMode.shortTitle) (\(allInputs.count) inputs)…"
      : "Generating Video from Source…"
    detail = allInputs.count > 1 ? "\(allInputs.count) staged clips/frames" : source.lastPathComponent
    errorMessage = nil

    let folder = AIMediaLibraryStore.shared.ensureStudioFolder()
    let tag = videoGenMode == .stitchBridge ? "ai-stitch" : (videoGenMode == .multiContextGen ? "ai-fusion" : "ai-video")
    let destination = Self.studioOutputURL(for: source, tag: tag, ext: "mp4", in: folder)
    let cfg = genVideoConfigDict(inputs: allInputs, previewTime: previewTime, recordLibrary: true)
    guard let cfgData = try? JSONSerialization.data(withJSONObject: cfg),
          let cfgString = String(data: cfgData, encoding: .utf8) else {
      isRunning = false
      return
    }

    runPython(script: script, arguments: [
      "generate-video", "--input", source.path, "--output", destination.path, "--config", cfgString,
    ]) { [weak self] line in
      self?.handleStreamLine(line)
    } onFinish: { [weak self] code, err in
      DispatchQueue.main.async {
        guard let self else { return }
        self.isRunning = false
        guard code == 0, FileManager.default.fileExists(atPath: destination.path) else {
          if self.errorMessage == nil {
            self.errorMessage = err.isEmpty ? "Video generation failed (exit \(code))" : err
          }
          return
        }
        AIMediaLibraryStore.shared.refresh()
        onDone(destination)
      }
    }
  }

  private func resolvedOutputExtension(for url: URL, isVideo: Bool) -> String {
    if isVideo { return videoCodec == .prores ? "mov" : "mp4" }
    if outputFormat != .auto { return outputFormat.rawValue }
    let ext = url.pathExtension.lowercased()
    return (ext == "jpg" || ext == "jpeg") ? "jpg" : "png"
  }

  static func studioOutputURL(for source: URL, tag: String, ext: String, in folder: URL) -> URL {
    let stem = source.deletingPathExtension().lastPathComponent
    var index = 1
    while true {
      let name = index == 1 ? "\(stem) (\(tag))" : "\(stem) (\(tag) \(index))"
      let cand = folder.appendingPathComponent(name).appendingPathExtension(ext)
      if !FileManager.default.fileExists(atPath: cand.path) { return cand }
      index += 1
    }
  }

  static func enhancedCopyURL(for url: URL, scale: Int, ext: String) -> URL {
    let folder = url.deletingLastPathComponent()
    let stem = url.deletingPathExtension().lastPathComponent
      .replacingOccurrences(of: #" \(enhanced[^)]*\)$"#, with: "", options: .regularExpression)
    let tag = scale > 1 ? "enhanced \(scale)x" : "enhanced"
    var index = 1
    while true {
      let name = index == 1 ? "\(stem) (\(tag))" : "\(stem) (\(tag) \(index))"
      let cand = folder.appendingPathComponent(name).appendingPathExtension(ext)
      if !FileManager.default.fileExists(atPath: cand.path) { return cand }
      index += 1
    }
  }

  private func configJSONDict(previewTime: Double, recordLibrary: Bool) -> [String: Any] {
    var dict: [String: Any] = [
      "node": selectedNodeID,
      "preset": preset.rawValue,
      "look": look.rawValue,
      "scale": scale,
      "model": model.rawValue,
      "tile_size": tileSize,
      "blend": blend,
      "denoise": denoise,
      "sharpen": sharpen,
      "deartifact": deartifact,
      "grain": grain,
      "exposure": exposure,
      "vibrance": vibrance,
      "shadows": shadows,
      "highlights": highlights,
      "tone_boost": toneBoost,
      "fps_mode": fpsMode.rawValue,
      "speed": videoSpeed,
      "stabilize": stabilize,
      "deinterlace": deinterlace,
      "codec": videoCodec.rawValue,
      "preview_time": previewTime,
      "record_library": recordLibrary,
    ]
    if let spot = activeSpot, spot.isValid {
      dict["spot_region"] = spot.toConfigDict()
    }
    return dict
  }

  private func genImageConfigDict(previewTime: Double, recordLibrary: Bool, seedOverride: Int?) -> [String: Any] {
    let seed = seedOverride ?? (Int(genSeedText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1)
    var dict: [String: Any] = [
      "node": selectedNodeID,
      "model": genModelChoice,
      "prompt": genPrompt,
      "negative_prompt": genNegativePrompt,
      "strength": genStrength,
      "steps": genSteps,
      "guidance": genGuidance,
      "aspect": genAspect.rawValue,
      "hires_scale": genHiResScale,
      "seed": seed,
      "preview_time": previewTime,
      "record_library": recordLibrary,
    ]
    if let spot = activeSpot, spot.isValid {
      dict["spot_region"] = spot.toConfigDict()
    }
    return dict
  }

  private func genVideoConfigDict(inputs: [URL] = [], previewTime: Double, recordLibrary: Bool) -> [String: Any] {
    let seed = Int(genSeedText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    var dict: [String: Any] = [
      "node": selectedNodeID,
      "mode": videoGenMode.rawValue,
      "inputs": inputs.map(\.path),
      "clip_meta": AIMediaStudioQueue.shared.serializedClipMeta(for: inputs),
      "bridge_style": bridgeStyle.rawValue,
      "bridge_duration": bridgeDuration,
      "context_strategy": contextStrategy.rawValue,
      "video_model": genVideoModelChoice,
      "end_frame": genEndFrameURL?.path ?? "",
      "hires_finish": genVideoHiResFinish,
      "preserve_audio": genVideoPreserveAudio,
      "motion": cameraMotion.rawValue,
      "motion_energy": videoMotionEnergy.rawValue,
      "camera_move": neuralCameraMove.rawValue,
      "subject_action": videoSubjectAction.rawValue,
      "look": look.rawValue,
      "speed": videoSpeed,
      "duration": genDuration,
      "fps": genFPS,
      "prompt": genPrompt,
      "negative_prompt": genNegativePrompt,
      "strength": genStrength,
      "steps": genSteps,
      "guidance": genGuidance,
      "seed": seed,
      "codec": videoCodec.rawValue,
      "preview_time": previewTime,
      "record_library": recordLibrary,
    ]
    if let spot = activeSpot, spot.isValid {
      dict["spot_region"] = spot.toConfigDict()
    }
    return dict
  }

  private func handleStreamLine(_ line: String) {
    guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = obj["type"] as? String else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      switch type {
      case "progress":
        if let p = obj["progress"] as? Double { self.progress = p }
        if let s = obj["stage"] as? String { self.stage = s }
        if let d = obj["detail"] as? String { self.detail = d }
      case "result":
        if let eng = obj["engine"] as? String { self.lastEngine = eng }
        if let seed = obj["seed"] as? Int, seed > 0 { self.lastSeed = seed }
        self.progress = 1.0
      case "error":
        self.errorMessage = obj["message"] as? String ?? "Unknown AI engine error"
      default:
        break
      }
    }
  }

  private func runPython(script: URL, arguments: [String], trackActive: Bool = true,
                         onLine: @escaping (String) -> Void,
                         onFinish: @escaping (Int32, String) -> Void) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: Self.pythonBinary)
    proc.arguments = [script.path] + arguments
    if ViewerPreferences.shared.priorityBoost { proc.qualityOfService = .userInteractive }
    let stdout = Pipe()
    let stderr = Pipe()
    proc.standardOutput = stdout
    proc.standardError = stderr
    if trackActive { activeProcess = proc }

    DispatchQueue.global(qos: .userInitiated).async {
      let ioLock = NSLock()
      var errChunks = Data()
      var partial = ""
      stdout.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
        var readyLines: [String] = []
        ioLock.withLock {
          partial += text
          while let range = partial.range(of: "\n") {
            let line = String(partial[..<range.lowerBound])
            partial = String(partial[range.upperBound...])
            if !line.isEmpty { readyLines.append(line) }
          }
        }
        for line in readyLines { onLine(line) }
      }
      stderr.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        guard !chunk.isEmpty else { return }
        ioLock.withLock { errChunks.append(chunk) }
      }
      do {
        try proc.run()
      } catch {
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        onFinish(1, error.localizedDescription)
        return
      }
      proc.waitUntilExit()
      stdout.fileHandleForReading.readabilityHandler = nil
      stderr.fileHandleForReading.readabilityHandler = nil
      let tail = stdout.fileHandleForReading.readDataToEndOfFile()
      let remainingPartial = ioLock.withLock { () -> String in
        let p = partial
        partial = ""
        return p
      }
      if let text = String(data: tail, encoding: .utf8), !text.isEmpty {
        for line in (remainingPartial + text).split(separator: "\n") {
          onLine(String(line))
        }
      } else if !remainingPartial.isEmpty {
        onLine(remainingPartial)
      }
      let tailErr = stderr.fileHandleForReading.readDataToEndOfFile()
      let errData = ioLock.withLock { () -> Data in
        errChunks.append(tailErr)
        return errChunks
      }
      let errBuf = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if trackActive {
        DispatchQueue.main.async { [weak self] in
          if self?.activeProcess === proc { self?.activeProcess = nil }
        }
      }
      onFinish(proc.terminationStatus, errBuf)
    }
  }
}

/// Interactive Before / After inspector with Split Curtain, Side-by-Side, Hold-Before,
/// and 1× / 2× / 4× zoomable pan loupe so fine texture restoration is crystal clear.
struct BeforeAfterSplitView: View {
  let before: NSImage
  let after: NSImage
  @Binding var split: CGFloat
  var engineLabel: String? = nil
  let onClose: () -> Void

  @State private var mode: MediaEnhanceModel.CompareMode = .split
  @State private var zoom: CGFloat = 1.0
  @State private var pan: CGSize = .zero
  @State private var panStart: CGSize?
  @State private var holdingBefore = false

  private var beforePx: String {
    guard let rep = before.representations.first, rep.pixelsWide > 0 else {
      return "\(Int(before.size.width))×\(Int(before.size.height))"
    }
    return "\(rep.pixelsWide)×\(rep.pixelsHigh)"
  }

  private var afterPx: String {
    guard let rep = after.representations.first, rep.pixelsWide > 0 else {
      return "\(Int(after.size.width))×\(Int(after.size.height))"
    }
    return "\(rep.pixelsWide)×\(rep.pixelsHigh)"
  }

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let dividerX = max(24, min(size.width - 24, size.width * split))
      ZStack {
        Color.black

        if mode == .sideBySide {
          HStack(spacing: 2) {
            compareImage(before, in: CGSize(width: size.width / 2 - 1, height: size.height))
              .overlay(alignment: .bottomLeading) {
                badge("BEFORE · \(beforePx)", color: .white).padding(10)
              }
            compareImage(after, in: CGSize(width: size.width / 2 - 1, height: size.height))
              .overlay(alignment: .bottomTrailing) {
                badge("AFTER · \(afterPx)", color: .mint).padding(10)
              }
          }
          .gesture(panGesture)
        } else if mode == .holdBefore {
          compareImage(holdingBefore ? before : after, in: size)
            .contentShape(Rectangle())
            .gesture(
              DragGesture(minimumDistance: 0)
                .onChanged { value in
                  if zoom > 1.01 {
                    let base = panStart ?? pan
                    if panStart == nil { panStart = pan }
                    pan = CGSize(width: base.width + value.translation.width, height: base.height + value.translation.height)
                  } else {
                    holdingBefore = true
                  }
                }
                .onEnded { _ in
                  holdingBefore = false
                  panStart = nil
                }
            )
        } else {
          ZStack {
            compareImage(after, in: size)
            compareImage(before, in: size)
              .mask(alignment: .leading) {
                Rectangle().frame(width: dividerX)
              }
            Rectangle()
              .fill(Color.white.opacity(0.9))
              .frame(width: 2, height: size.height)
              .shadow(color: .black.opacity(0.8), radius: 3)
              .position(x: dividerX, y: size.height / 2)
              .allowsHitTesting(false)
            Circle()
              .fill(.ultraThinMaterial)
              .frame(width: 34, height: 34)
              .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.white))
              .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1.5))
              .shadow(radius: 6)
              .position(x: dividerX, y: size.height / 2)
              .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                  split = max(0.04, min(0.96, value.location.x / max(size.width, 1)))
                }
              )
          }
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0)
              .onChanged { value in
                if zoom > 1.01 && abs(value.startLocation.x - dividerX) > 36 {
                  let base = panStart ?? pan
                  if panStart == nil { panStart = pan }
                  pan = CGSize(width: base.width + value.translation.width, height: base.height + value.translation.height)
                } else {
                  split = max(0.04, min(0.96, value.location.x / max(size.width, 1)))
                }
              }
              .onEnded { _ in panStart = nil }
          )
        }
      }
      .overlay(alignment: .topLeading) {
        badge(holdingBefore ? "BEFORE (HOLDING) · \(beforePx)" : "BEFORE · \(beforePx)", color: .white)
          .padding(.top, 46).padding(.leading, 14)
      }
      .overlay(alignment: .topTrailing) {
        HStack(spacing: 6) {
          badge("AFTER · \(afterPx)" + (engineLabel.map { " · \($0)" } ?? ""), color: .mint)
          Button(action: onClose) {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 16))
              .foregroundStyle(.white.opacity(0.85))
          }
          .buttonStyle(.borderless)
          .help("Exit Before/After Comparison")
        }
        .padding(.top, 46).padding(.trailing, 14)
      }
      .overlay(alignment: .bottom) {
        HStack(spacing: 8) {
          Picker("", selection: $mode) {
            ForEach(MediaEnhanceModel.CompareMode.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .frame(width: 215)

          Divider().frame(height: 16).background(Color.white.opacity(0.25))

          ForEach([1.0, 2.0, 4.0], id: \.self) { level in
            Button("\(Int(level))×") {
              withAnimation(.easeOut(duration: 0.15)) {
                zoom = level
                if level <= 1.01 { pan = .zero }
              }
            }
            .buttonStyle(.bordered)
            .tint(abs(zoom - level) < 0.05 ? .accentColor : .white.opacity(0.6))
          }
          if zoom > 1.01 {
            Button("Reset Pan") { withAnimation(.easeOut(duration: 0.15)) { pan = .zero } }
              .buttonStyle(.borderless)
              .font(.caption2)
          }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .padding(.bottom, 14)
      }
    }
    .environment(\.colorScheme, .dark)
  }

  private func compareImage(_ img: NSImage, in box: CGSize) -> some View {
    Image(nsImage: img)
      .resizable()
      .interpolation(.high)
      .scaledToFit()
      .scaleEffect(zoom)
      .offset(pan)
      .frame(width: max(box.width, 1), height: max(box.height, 1))
      .clipped()
  }

  private var panGesture: some Gesture {
    DragGesture(minimumDistance: 2)
      .onChanged { value in
        guard zoom > 1.01 else { return }
        let base = panStart ?? pan
        if panStart == nil { panStart = pan }
        pan = CGSize(width: base.width + value.translation.width, height: base.height + value.translation.height)
      }
      .onEnded { _ in panStart = nil }
  }

  private func badge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.caption2.weight(.bold).monospacedDigit())
      .foregroundStyle(color)
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(Color.black.opacity(0.68), in: Capsule())
  }
}

/// Inline Local & Fleet GPU AI Studio drawer inside Barista View.
struct MediaEnhanceStudioDrawer: View {
  @ObservedObject var viewerModel: ViewerModel
  @ObservedObject var media: MediaState
  @ObservedObject var enhance: MediaEnhanceModel
  @ObservedObject private var library = AIMediaLibraryStore.shared
  @ObservedObject private var uiPrefs = SidebarPreferences.shared

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "camera.aperture")
          .foregroundStyle(.secondary)
        Text("Media Inspector")
          .font(uiPrefs.font(15, weight: .semibold))
        Spacer()
        Button { enhance.analyze(media) } label: {
          Label("Auto AI", systemImage: "eye.fill")
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(enhance.isRunning)
        .help("Inspect with Vision AI & auto-pick restoration settings / prompt")

        Button {
          enhance.clearPreview()
          viewerModel.showsEnhanceStudio = false
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 13, weight: .bold))
            .frame(width: max(30, uiPrefs.scaled(30)), height: max(30, uiPrefs.scaled(30)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("Close AI Studio (E)")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .padding(.top, 28)

      Picker("", selection: $enhance.studioTab) {
        ForEach([MediaEnhanceModel.StudioTab.enhance, .genImage, .genVideo, .library]) { tab in
          Text(tab.title).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.horizontal, 12)
      .padding(.bottom, 8)

      Divider()

      ScrollView(.vertical, showsIndicators: true) {
        VStack(alignment: .leading, spacing: 12) {
          if enhance.studioTab != .library {
            if !enhance.autoDetectSummary.isEmpty {
              Text(enhance.autoDetectSummary)
                .font(uiPrefs.font(12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }

            if viewerModel.tiles.count > 1 {
              Button {
                AIMediaStudioQueue.shared.replace(with: viewerModel.tiles.map(\.url))
                ViewerController.shared.openAIStudio()
              } label: {
                HStack(spacing: 6) {
                  Label("Open \(viewerModel.tiles.count) Tiles in Media Lab", systemImage: "film.stack")
                    .font(uiPrefs.font(12.5, weight: .medium))
                  Spacer()
                  Image(systemName: "arrow.up.right").font(.caption2)
                }
              }
              .buttonStyle(.bordered)
              .controlSize(uiPrefs.controlSize)
              .help("Stage all open tiles into Media Lab for Multi-Clip Stitch or Multi-Source Fusion")
            }

            DisclosureGroup("Hardware (\(enhance.nodeChoices.first(where: { $0.id == enhance.selectedNodeID })?.title ?? "Auto"))") {
              computeFleetCard
                .padding(.top, 6)
            }
            .font(uiPrefs.font(12.5, weight: .semibold))
          }

          if let analysis = enhance.analysis, enhance.studioTab != .library {
            VStack(alignment: .leading, spacing: 4) {
              Label("Vision Diagnosis", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.mint)
              Text(analysis.diagnosis)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.mint.opacity(0.25), lineWidth: 0.75))
          }

          switch enhance.studioTab {
          case .enhance:
            enhanceControls
          case .genImage:
            genImageControls
          case .genVideo:
            genVideoControls
          case .subjects, .library:
            embeddedLibrary
          }

          if let err = enhance.errorMessage {
            Text(err)
              .font(.caption2)
              .foregroundStyle(.orange)
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
          }
        }
        .padding(12)
      }

      Divider()
      footerBar
    }
    .frame(width: min(560, max(388, uiPrefs.scaled(396).rounded())))
    .background(.ultraThinMaterial)
    .overlay(alignment: .leading) { Divider() }
    .environment(\.colorScheme, .dark)
    .baristaScaledUI(uiPrefs.uiScale)
    .onAppear {
      enhance.probeNodes()
      library.refresh()
      enhance.autoConfigure(for: viewerModel.tiles.map(\.url), respectCurrentTab: true)
      if media.isVideo && enhance.preset == .photoClarity {
        enhance.apply(preset: .videoRestore)
      } else if !media.isVideo && media.pixelated && enhance.preset == .photoClarity {
        enhance.apply(preset: .pixelArt)
      }
    }
  }

  private var computeFleetCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Compute Fleet").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button { AIFleetConfig.openConfigInEditor() } label: {
          Image(systemName: "slider.horizontal.3").font(.caption2)
        }
        .buttonStyle(.borderless)
        .help("Edit ~/.config/barista/ai_fleet.json")
        if enhance.probingNodes {
          ProgressView().controlSize(.mini)
        } else {
          Button { enhance.probeNodes() } label: {
            Image(systemName: "arrow.clockwise").font(.caption2)
          }
          .buttonStyle(.borderless)
          .help("Re-probe configured local & remote GPUs")
        }
      }
      Picker("", selection: $enhance.selectedNodeID) {
        ForEach(enhance.nodeChoices, id: \.id) { choice in
          Text(choice.title).tag(choice.id)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if !enhance.nodes.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(enhance.nodes) { info in
            HStack(spacing: 6) {
              Circle()
                .fill(info.reachable ? (info.id == "local" || info.isNeuralReady || info.isImageGenReady ? Color.green : Color.orange) : Color.red.opacity(0.6))
                .frame(width: 7, height: 7)
              Text(info.label)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
              Spacer(minLength: 4)
              if info.reachable && info.id != "local" {
                if enhance.studioTab == .enhance {
                  if info.isNeuralReady {
                    Text("\(info.models.count) SR · \(info.vramBadge)")
                      .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                  } else if info.cuda {
                    Button("Setup SR") { enhance.setupNode(info.id) }
                      .buttonStyle(.bordered).controlSize(uiPrefs.controlSize).disabled(enhance.isRunning)
                  }
                } else {
                  if info.isImageGenReady || info.isVideoGenReady {
                    let tag = info.isVideoGenReady ? "I2V+Img" : "ImgGen"
                    Text("\(tag) · \(info.vramBadge)")
                      .font(.caption2.monospacedDigit()).foregroundStyle(.mint)
                  } else if info.cuda {
                    Button("Setup Gen") { enhance.setupGenModels(nodeID: info.id, pack: "sdxl_turbo") }
                      .buttonStyle(.bordered).controlSize(uiPrefs.controlSize).disabled(enhance.isRunning)
                  }
                }
              } else if info.id == "local" {
                Text(info.vlmModels.isEmpty ? "Metal + VT" : "Metal + VLM")
                  .font(.caption2).foregroundStyle(.secondary)
              } else {
                Text("Offline").font(.caption2).foregroundStyle(.tertiary)
              }
            }
          }
        }
        .padding(7)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
      }
    }
  }

  @ViewBuilder
  private var enhanceControls: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Preset").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
        ForEach(EnhancePreset.allCases) { p in
          let selected = enhance.preset == p
          Button { enhance.apply(preset: p) } label: {
            HStack(spacing: 5) {
              Image(systemName: p.symbol).font(.caption2)
              Text(p.title).font(.caption2.weight(selected ? .semibold : .regular)).lineLimit(1)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.32) : Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.10), lineWidth: 1))
          }
          .buttonStyle(.plain)
        }
      }
    }

    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Upscale Factor").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if let px = media.pixelSize {
          Text("\(Int(px.width) * enhance.scale) × \(Int(px.height) * enhance.scale) px")
            .font(.caption2.monospacedDigit()).foregroundStyle(.mint)
        }
      }
      Picker("", selection: $enhance.scale) {
        Text("1× Restore").tag(1)
        Text("2× HD/4K").tag(2)
        Text("4× Ultra").tag(4)
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      Picker("Neural Model", selection: $enhance.model) {
        ForEach(EnhanceModelChoice.allCases) { Text($0.title).tag($0) }
      }
      .font(.caption)

      Picker("Color Look", selection: $enhance.look) {
        ForEach(EnhanceLook.allCases) { Text($0.title).tag($0) }
      }
      .font(.caption)

      if !media.isVideo {
        HStack {
          Picker("Tile", selection: $enhance.tileSize) {
            Text("256px").tag(256)
            Text("512px").tag(512)
            Text("768px").tag(768)
            Text("1024px").tag(1024)
          }
          .font(.caption)
          Picker("Format", selection: $enhance.outputFormat) {
            ForEach(OutputImageFormat.allCases) { Text($0.title).tag($0) }
          }
          .font(.caption)
        }
      }
    }

    DisclosureGroup("Restoration & Detail Fine-Tuning") {
      VStack(alignment: .leading, spacing: 8) {
        sliderRow("Blend with Original", value: $enhance.blend)
        sliderRow("Denoise", value: $enhance.denoise)
        sliderRow("Sharpen / Deblur", value: $enhance.sharpen)
        sliderRow("De-JPEG / Deband", value: $enhance.deartifact)
        sliderRow("Organic Film Grain", value: $enhance.grain)
      }
      .padding(.top, 4)
    }
    .font(.caption.weight(.semibold))

    DisclosureGroup("Color & Tone Grading") {
      VStack(alignment: .leading, spacing: 7) {
        signedSliderRow("Exposure", value: $enhance.exposure)
        signedSliderRow("Vibrance", value: $enhance.vibrance)
        signedSliderRow("Shadows Lift", value: $enhance.shadows)
        signedSliderRow("Highlights", value: $enhance.highlights)
        Toggle("Auto Dynamic Tone Boost", isOn: $enhance.toneBoost).font(.caption)
      }
      .padding(.top, 4)
    }
    .font(.caption.weight(.semibold))

    if media.isVideo {
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        Text("Video AI & Hardware Encode").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Picker("Motion / FPS", selection: $enhance.fpsMode) {
          ForEach(EnhanceVideoFPS.allCases) { Text($0.title).tag($0) }
        }
        .font(.caption)
        Picker("Speed", selection: $enhance.videoSpeed) {
          Text("0.5× Smooth Slow-Mo").tag(0.5)
          Text("1× Original").tag(1.0)
          Text("1.5× Fast").tag(1.5)
          Text("2× Timelapse").tag(2.0)
        }
        .font(.caption)
        Picker("Output Codec", selection: $enhance.videoCodec) {
          ForEach(EnhanceVideoCodec.allCases) { Text($0.title).tag($0) }
        }
        .font(.caption)
        Toggle("Deinterlace (bwdif)", isOn: $enhance.deinterlace).font(.caption)
        Toggle("Stabilize Camera (2-Pass VidStab)", isOn: $enhance.stabilize).font(.caption)
      }
    }

    Toggle("Index in AI Media Studio", isOn: $enhance.saveToStudioLibrary)
      .font(.caption)
  }

  @ViewBuilder
  private var genImageControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Image-to-Image from Current Media")
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Text("Runs local diffusion on your configured GPU fleet or local style fallback, with optional Hi-Res Fix.")
        .font(.caption2).foregroundStyle(.secondary)

      if !enhance.availableGenImageModels.isEmpty {
        Picker("Checkpoint", selection: $enhance.genModelChoice) {
          Text("Auto Best").tag("auto")
          ForEach(enhance.availableGenImageModels, id: \.self) { m in
            Text(m).tag(m)
          }
        }
        .font(.caption)
      }

      Text("Prompt").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
      TextEditor(text: $enhance.genPrompt)
        .font(.caption)
        .frame(height: 64)
        .padding(4)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(MediaEnhanceModel.styleChips, id: \.self) { chip in
            Button(chip) {
              if enhance.genPrompt.isEmpty { enhance.genPrompt = chip }
              else { enhance.genPrompt += ", \(chip)" }
            }
            .font(uiPrefs.font(12))
            .buttonStyle(.bordered)
            .controlSize(uiPrefs.controlSize)
          }
        }
      }

      sliderRow("Transformation Strength", value: $enhance.genStrength, range: 0.15...0.95)

      Picker("Hi-Res Fix Upscale", selection: $enhance.genHiResScale) {
        Text("Off").tag(1)
        Text("2× UltraSharp").tag(2)
        Text("4× UltraSharp").tag(4)
      }
      .pickerStyle(.segmented)

      DisclosureGroup("Advanced Diffusion & Seed") {
        VStack(alignment: .leading, spacing: 7) {
          Text("Negative Prompt").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          TextField("blurry, artifacts, watermark", text: $enhance.genNegativePrompt)
            .textFieldStyle(.roundedBorder)
            .font(.caption)
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text("Inference Steps").font(.caption2)
              Spacer()
              Text("\(enhance.genSteps)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(enhance.genSteps) }, set: { enhance.genSteps = Int($0.rounded()) }), in: 4...40)
              .controlSize(.small)
          }
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text("Guidance (CFG)").font(.caption2)
              Spacer()
              Text(String(format: "%.1f", enhance.genGuidance)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $enhance.genGuidance, in: 1...12, step: 0.5)
              .controlSize(.small)
          }
          HStack {
            Picker("Count", selection: $enhance.genBatchCount) {
              Text("1").tag(1)
              Text("2").tag(2)
              Text("4").tag(4)
            }
            .pickerStyle(.segmented)
            .frame(width: 110)
            TextField("Seed", text: $enhance.genSeedText)
              .textFieldStyle(.roundedBorder)
              .font(.caption)
            if let lastSeed = enhance.lastSeed {
              Button("↺") { enhance.genSeedText = "\(lastSeed)" }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Reuse last seed (\(lastSeed))")
            }
          }
        }
        .padding(.top, 5)
      }
      .font(.caption.weight(.semibold))
    }
  }

  @ViewBuilder
  private var genVideoControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Transformative Local Video AI")
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Text("Run Neural I2V, spatiotemporal Neural V2V restyle, First→Last Frame morphing, or seamless Clip Extension locally on your GPU.")
        .font(.caption2).foregroundStyle(.secondary)

      Picker("Video Engine", selection: $enhance.videoGenMode) {
        ForEach(VideoGenMode.allCases) { Text($0.title).tag($0) }
      }
      .font(.caption)

      if !enhance.availableGenVideoModels.isEmpty && enhance.videoGenMode.usesNeuralDiffusion {
        Picker("Video Model", selection: $enhance.genVideoModelChoice) {
          Text("Auto Best").tag("auto")
          ForEach(enhance.availableGenVideoModels, id: \.self) { m in
            Text(m).tag(m)
          }
        }
        .font(.caption)
      }

      if enhance.videoGenMode == .firstLastBridge {
        VStack(alignment: .leading, spacing: 5) {
          HStack {
            Text("End Frame (Target)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            Button("Choose…") { pickEndFrame() }
              .buttonStyle(.bordered).controlSize(.small)
          }
          if let endURL = enhance.genEndFrameURL {
            HStack(spacing: 6) {
              Image(systemName: "photo.on.rectangle.angled").foregroundStyle(.mint)
              Text(endURL.lastPathComponent).font(.caption2).lineLimit(1).truncationMode(.middle)
              Spacer()
              Button { enhance.genEndFrameURL = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
            }
            .padding(6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
          } else {
            Text("Pick an end image—or open 2 tiles together to auto-bridge Tile 1 → Tile 2.")
              .font(.caption2).foregroundStyle(.orange)
          }
        }
        .onAppear {
          if enhance.genEndFrameURL == nil, let other = viewerModel.tiles.first(where: { $0 !== media }) {
            enhance.genEndFrameURL = other.url
          }
        }
      }

      if enhance.videoGenMode == .stitchBridge {
        Picker("Bridge Transition", selection: $enhance.bridgeStyle) {
          ForEach(BridgeStyle.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        Text(enhance.bridgeStyle.subtitle).font(.caption2).foregroundStyle(.secondary)
        if enhance.bridgeStyle != .cut {
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text("Bridge Duration").font(.caption2)
              Spacer()
              Text(String(format: "%.1f s", enhance.bridgeDuration)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $enhance.bridgeDuration, in: 1.5...4.0, step: 0.5).controlSize(.small)
          }
        }
        Toggle("Preserve Original Audio", isOn: $enhance.genVideoPreserveAudio).font(.caption)
        Text("Uses all \(viewerModel.tiles.count) open tiles in order. Open in AI Media Lab to add/reorder more clips.")
          .font(.caption2).foregroundStyle(.mint)
      }

      if enhance.videoGenMode == .multiContextGen {
        Picker("Synthesis Strategy", selection: $enhance.contextStrategy) {
          ForEach(MultiContextStrategy.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        Text(enhance.contextStrategy.subtitle).font(.caption2).foregroundStyle(.secondary)
      }

      if enhance.videoGenMode == .neuralV2V {
        sliderRow("V2V Transform Strength", value: $enhance.genStrength, range: 0.25...0.90)
        Toggle("Preserve Original Audio Track", isOn: $enhance.genVideoPreserveAudio).font(.caption)
      }

      if enhance.videoGenMode == .extendClip {
        Text("Extracts the final frame, generates a continuation clip, and seamlessly joins both into one video.")
          .font(.caption2).foregroundStyle(.mint)
      }

      if enhance.videoGenMode == .v2vRestyle {
        Picker("Color Look", selection: $enhance.look) {
          ForEach(EnhanceLook.allCases) { Text($0.title).tag($0) }
        }
        .font(.caption)
        Picker("Playback Speed", selection: $enhance.videoSpeed) {
          Text("0.5× Smooth Slow-Mo").tag(0.5)
          Text("1× Original").tag(1.0)
          Text("1.5× Fast").tag(1.5)
          Text("2× Timelapse").tag(2.0)
        }
        .font(.caption)
      } else {
        if enhance.videoGenMode == .cinematicMotion || enhance.videoGenMode == .hybridRestyleMotion || enhance.videoGenMode == .auto {
          Picker("Camera Motion", selection: $enhance.cameraMotion) {
            ForEach(CameraMotionStyle.allCases) { Text($0.title).tag($0) }
          }
          .font(.caption)
        }

        if !enhance.videoGenMode.usesNeuralDiffusion {
          Picker("Color Look", selection: $enhance.look) {
            ForEach(EnhanceLook.allCases) { Text($0.title).tag($0) }
          }
          .font(.caption)
        }

        VStack(alignment: .leading, spacing: 2) {
          HStack {
            Text("Duration").font(.caption2)
            Spacer()
            Text(String(format: "%.1f s", enhance.genDuration)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
          }
          Slider(value: $enhance.genDuration, in: 2...8, step: 0.5)
            .controlSize(.small)
        }

        Picker("Frame Rate", selection: $enhance.genFPS) {
          Text("16 fps").tag(16)
          Text("24 fps").tag(24)
          Text("30 fps").tag(30)
          Text("60 fps").tag(60)
        }
        .pickerStyle(.segmented)
      }

      if enhance.videoGenMode.usesNeuralDiffusion {
        Toggle("Auto 2× UltraSharp GPU Finish", isOn: $enhance.genVideoHiResFinish)
          .font(.caption)
          .help("Automatically upscales the generated neural clip 2× via 4x-UltraSharp for crisp 1080p/4K output")
      }

      Text("Motion / Transformation Prompt").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
      TextEditor(text: $enhance.genPrompt)
        .font(.caption)
        .frame(height: 60)
        .padding(4)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

      if let gpu = enhance.nodes.first(where: { $0.id != "local" && $0.reachable && $0.cuda }) {
        HStack(spacing: 6) {
          if !gpu.genVideoModels.contains(where: { $0.lowercased().contains("wan") }) {
            Button {
              enhance.setupGenModels(nodeID: gpu.id, pack: "wan22_ti2v_5b")
            } label: {
              Label("Install Wan 2.2 5B", systemImage: "arrow.down.circle").font(.caption2)
            }
            .buttonStyle(.bordered).controlSize(.small).disabled(enhance.isRunning)
          }
          if !gpu.genVideoModels.contains(where: { $0.lowercased().contains("ltx") }) {
            Button {
              enhance.setupGenModels(nodeID: gpu.id, pack: "ltx_video")
            } label: {
              Label("Install LTX-Video", systemImage: "arrow.down.circle").font(.caption2)
            }
            .buttonStyle(.bordered).controlSize(.small).disabled(enhance.isRunning)
          }
        }
      }
    }
  }

  private func pickEndFrame() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.image, .movie]
    if panel.runModal() == .OK, let url = panel.url {
      enhance.genEndFrameURL = url.standardizedFileURL
    }
  }

  @ViewBuilder
  private var embeddedLibrary: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Recent AI Studio (\(library.items.count))")
          .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button("Full Gallery") {
          ViewerController.shared.openAIStudio()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      if library.items.isEmpty {
        Text("Enhanced & generated outputs saved to AI Studio appear here automatically.")
          .font(.caption2).foregroundStyle(.secondary).padding(.vertical, 12)
      } else {
        ForEach(library.items.prefix(15)) { entry in
          HStack(spacing: 8) {
            Image(systemName: entry.isVideo ? "film.fill" : "photo.fill")
              .foregroundStyle(entry.badgeColor)
              .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.outputURL.lastPathComponent)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
              Text(entry.prompt.isEmpty ? entry.engine : entry.prompt)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            Button {
              media.show(entry.outputURL)
            } label: {
              Image(systemName: "arrow.right.circle")
            }
            .buttonStyle(.borderless)
            .help("Load in Current Window")
          }
          .padding(6)
          .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
      }
    }
  }

  private var footerBar: some View {
    VStack(spacing: 8) {
      if enhance.isRunning {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(enhance.stage).font(.caption.weight(.semibold)).lineLimit(1)
            Spacer()
            Text("\(Int((enhance.progress * 100).rounded()))%").font(.caption2.monospacedDigit())
            Button("Cancel") { enhance.cancel() }
              .buttonStyle(.bordered)
              .controlSize(uiPrefs.controlSize)
          }
          ProgressView(value: enhance.progress)
          if !enhance.detail.isEmpty {
            Text(enhance.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }

      switch enhance.studioTab {
      case .enhance:
        HStack(spacing: 6) {
          Button {
            enhance.previewSplit(for: media)
          } label: {
            Label("Preview", systemImage: "rectangle.split.2x1")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .disabled(enhance.isRunning)

          Button {
            enhance.render(media: media, replacing: false)
          } label: {
            Label("Save Copy", systemImage: "sparkles")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .disabled(enhance.isRunning)
        }
        HStack(spacing: 8) {
          Button("Replace Original") {
            enhance.render(media: media, replacing: true)
          }
          .font(.caption2)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .disabled(enhance.isRunning)
          if viewerModel.tiles.count > 1 {
            Text("·").foregroundStyle(.tertiary)
            Button("Batch All \(viewerModel.tiles.count) Tiles") {
              enhance.enhanceBatch(sources: viewerModel.tiles.map(\.url)) { outputs in
                if outputs.count > 1 { _ = ViewerController.shared.open(outputs) }
                else if let first = outputs.first { _ = ViewerController.shared.open(first) }
              }
            }
            .font(.caption2)
            .buttonStyle(.borderless)
            .foregroundStyle(.mint)
            .disabled(enhance.isRunning)
          }
        }

      case .genImage:
        HStack(spacing: 6) {
          Button {
            enhance.previewSplit(for: media)
          } label: {
            Label("Preview", systemImage: "rectangle.split.2x1")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .disabled(enhance.isRunning)

          Button {
            let ts = media.isVideo ? max(0, media.player?.currentTime().seconds ?? 0) : 0
            enhance.generateImage(from: media.url, previewTime: ts.isFinite ? ts : 0, batchCount: enhance.genBatchCount) { outputs in
              if outputs.count > 1 {
                _ = ViewerController.shared.open(outputs)
              } else if let first = outputs.first {
                media.show(first)
                media.show(status: "Generated \(first.lastPathComponent)")
              }
            }
          } label: {
            Label(enhance.genBatchCount > 1 ? "Generate (\(enhance.genBatchCount))" : "Generate", systemImage: "sparkles")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .disabled(enhance.isRunning)
        }

      case .genVideo:
        Button {
          let ts = media.isVideo ? max(0, media.player?.currentTime().seconds ?? 0) : 0
          let extra = enhance.videoGenMode.usesMultiSource ? viewerModel.tiles.map(\.url) : []
          enhance.generateVideo(from: media.url, additionalInputs: extra, previewTime: ts.isFinite ? ts : 0) { outURL in
            _ = ViewerController.shared.open(outURL)
          }
        } label: {
          Label(
            enhance.videoGenMode.usesMultiSource
              ? "\(enhance.videoGenMode.shortTitle) (\(viewerModel.tiles.count) Tiles)"
              : "Generate Video & Open",
            systemImage: enhance.videoGenMode.symbol
          )
          .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(enhance.isRunning)

      case .subjects, .library:
        Button {
          ViewerController.shared.openAIStudio()
        } label: {
          Label("Open Full AI Media Studio Window", systemImage: "sparkles.rectangle.stack")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
      }
    }
    .padding(12)
  }

  private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = 0...1) -> some View {
    BaristaSliderRow(title: title, value: value, range: range)
  }

  private func signedSliderRow(_ title: String, value: Binding<Double>) -> some View {
    BaristaSliderRow(title: title, value: value, range: -1...1, signed: true)
  }
}
