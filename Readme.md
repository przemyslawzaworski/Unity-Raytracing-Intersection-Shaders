# Unity Ray Tracing – Intersection Shaders

A Unity 6 demonstration of hardware-accelerated procedural geometry using DirectX Raytracing (DXR) intersection shaders, without native plugins.

![Procedural primitives rendered using DXR](Image.jpg)

## How it works

- Procedural primitives are represented by axis-aligned bounding boxes (AABBs) in a ray tracing acceleration structure.
- DXR performs hardware-accelerated traversal. Custom intersection shaders calculate the actual ray–primitive intersections and report hits using `ReportHit()`.
- A progressive path tracer renders diffuse, metallic and dielectric surfaces, including reflections, refractions, anti-aliasing and depth of field.
- Rays that miss geometry sample an HDR panorama captured from Unity's procedural skybox.

## Requirements

- Unity 6 (6000.0.68f1), Built-in Render Pipeline
- Windows, Direct3D 12 and a DXR-capable GPU
- Active Input Handling: Input Manager (Old)
- Linear color space (recommended)

Open `Assets/Demo.unity` and enter Play Mode. Hold the left mouse button and move the mouse to orbit the scene.

## Credits

Inspired by [Ray Tracing - Primitives](https://www.shadertoy.com/view/tl23Rm) by Reinder Nijhoff (2019), with intersection techniques based on [Inigo Quilez's articles](https://iquilezles.org/articles/intersectors/).
