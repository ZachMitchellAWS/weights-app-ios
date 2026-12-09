# BullMuscleMap · iOS integration

Copy the BullMuscleMap folder into your repository (for example, Packages/BullMuscleMap). In Xcode, add that folder as a local Swift package and link the BullMuscleMap product to your existing app target. The package targets iOS 16+ and loads the bundled SceneKit mesh and masks offline through Bundle.module.

Place this view inside your existing workout detail screen. Supply your own region weights from workout state.

```swift
import BullMuscleMap

// Inside your SwiftUI view’s body
BullMuscleMapView(highlight: .weights(["outerQuads": 1, "gluteMax": 0.8]),
                  softness: 0.45)
    .frame(height: 320)
```

The model is sculpt v15 with muscle map v3. Both sides share each region’s weight. Values range from 0 (graphite) to 1 (full amber); omitted regions are zero. Softness ranges from 0 (sharp boundaries) to 1 (widest surface falloff). For review, pass .all or .region("innerCalf"). The angle parameter sets the starting horizontal rotation in degrees; the viewer supports drag and pinch. BullAsset.squat supplies editable draft display weights for a back squat.

## Region IDs

Read BullAsset.regions at runtime for display names, family, and stable ID. Use the ID strings below for exercise mappings.

- **Chest** — `upperChest`, `midLowerChest`
- **Shoulders** — `frontDelts`, `sideDelts`, `rearDelts`
- **Arms** — `biceps`, `brachialis`, `tricepsLong`, `tricepsLateral`, `forearmFlexors`, `forearmExtensors`, `brachioradialis`
- **Back** — `upperTraps`, `midTraps`, `lowerTraps`, `rotatorCuff`, `lats`, `spinalErectors`
- **Core** — `upperAbs`, `lowerAbs`, `obliques`, `serratus`
- **Glutes & thighs** — `gluteMax`, `upperGlutes`, `centralQuads`, `outerQuads`, `innerQuads`, `adductors`, `outerHamstrings`, `innerHamstrings`, `hipFlexors`
- **Lower legs** — `innerCalf`, `outerCalf`, `soleus`, `tibialis`
- **Neck** — `frontSideNeck`, `rearNeck`

Map v3 includes 37 selectable regions. Existing midLowerTraps weights apply to both trap regions unless a specific weight overrides them. Isolating midLowerTraps selects both. Lats include teres major and tricepsLateral includes the medial head. Hip flexors use a surface representation of the TFL and anterior hip crease.

## Whole-figure shading

Use `BullMuscleMapView(highlight: .wholeFigure())` for solid amber across the body, head and horns. For a lighter tint use `.wholeFigure(intensity: 0.4)`. Intensity ranges from zero (graphite) to one (full amber). Surface lighting still reveals the sculpt. In the offline viewer choose **Whole figure · amber**. Existing `.all` calls continue to highlight the mapped muscle regions.
