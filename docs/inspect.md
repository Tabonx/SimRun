# The layer tree

SkyRoom keeps a live copy of an app's layer tree on the Mac, for the inspector's tab Layers and `skyroom inspect`. The copy is made
of the Mac's own `CALayer`s, so the Mac's CoreAnimation draws it as the app's does. Layers of other processes, Metal and video get
an orange stand-in, contents that didn't come across a blue one.

## In the app

- **Which layers changed comes from CoreAnimation.** A commit calls `-[CALayer _copyRenderLayer:layerFlags:commitFlags:]` on every
  changed layer and on those above it. `inspect.m` swizzles it once someone watches and compares the noted layers with what was
  last sent. Without the method the whole tree is compared four times a second.
- **What changed** is worked out from the properties. CoreAnimation's flags are private and may differ between runtimes.
- **Forgetting.** The Mac drops every node the screen can no longer reach, and the app must forget exactly the same. It works that
  out in **the tree as it was sent**, not its current one: they differ when a layer leaves together with its superlayer. A mistake
  shows as `(missing #12)`, and `skyroom inspect --check` finds it.
- If the Mac falls behind, the app drops the batch and sends the whole tree again. Sending never waits on the main thread.
- A batch is a property list, node 1 is the screen. Only changed properties are sent, and `unset` for those back at their default.

## Contents

- A backing store gives its image with `CABackingStoreCopyCGImage`, its color with `CABackingStoreCopyTintColor` (private). It
  returns the same `CGImage` until the layer draws again, so the image's address names the picture and nothing is hashed.
- Text is a mask: the backing store has only alpha, the color is its tint.
- An SF Symbol is a `CATintedImage`, whose `-image` and `-tint` have to be called, as KVC throws. SwiftUI puts a symbol's color in
  the layer's `contentsMultiplyColor`.

## Special layers

`CABackdropLayer`, `CAPortalLayer`, `CASDFLayer`, `CASDFElementLayer` and `CAFilter` are the same classes on the Mac, with the
same 44 filter types. They are copied as themselves:

- Filters support secure coding, so each comes with its parameters without knowing their keys. The archive comes from the app, so
  only a fixed list of classes is read.
- `cornerRadii` is a struct of 64 bytes, which secure coding refuses, so it goes as its type encoding and bytes.
- A portal's `sourceLayer` and the layer a glass shape takes its size from (`matches`) go as node IDs. Layer names are copied, as
  the glass filters find their siblings by name.
- **Classify by class, not name.** `SwiftUI.SDFLayer` is a plain container, and copied as a `CASDFLayer` it drew a rainbow.
- **KVC on a CALayer isn't only properties.** It stores any key it is given, so `valueForKey:@"_usesCornerRadii"` reads nil
  instead of calling the method.
- An animation has an absolute `beginTime` on the mach clock, which both sides share, so the copy plays it at the app's moment.
  The tree shows model values.

## Drawing

- `-renderInContext:` leaves out filters, backdrops, SDF layers and portals, and flattens 3D. Pictures are drawn with `CARenderer`
  into a Metal texture. It draws only what is committed **after** the layer was given to it, and its rows come out bottom-up.
- The screen layer is `geometryFlipped`, so everything under it needs no conversion.
- In 3D each layer is a plane in a `CATransformLayer` (`layerscene.m`), one level above its superlayer and above every earlier
  plane it overlaps. Nothing is flattened there, so opacity and `masksToBounds` are applied by hand. SDF layers have only an
  outline, as their distance fields mean something only composited.

## Picking

`-nodesAtPoint:` (`layermirror.m`) goes through the layers front to back, those that draw something at the point first. A
full-screen clear overlay so never hides what is below.

- Order is `zPosition`, then the tree. SwiftUI puts a glass above what is on it, so among equals the layer with a Liquid Glass
  backdrop is the hindmost.
- A backdrop counts if it has filters, a Liquid Glass one only inside its shapes, one with `captureOnly` not at all.
- What a portal shows doesn't count.
- SwiftUI doesn't tell which layer is whose. So `--at` lists the accessibility elements beside the layers, and the seen one
  usually has about the front layer's frame.

## Editing and moments

- An edit goes through the view when the layer is a view's, so UIKit agrees. It comes back as a batch, which shows what the app
  really did.
- 2D and 3D show the layers of one moment, since nothing may move under the pointer. The app runs on.
- The tree lists views, as Xcode does. A view controller comes from `-[UIView _viewDelegate]`.

## Not supported

- In 3D: rounded clipping, `mask` layers and portals.
- Liquid Glass capsules of buttons are missing in the copy.
- Wide color: pictures are sRGB.
