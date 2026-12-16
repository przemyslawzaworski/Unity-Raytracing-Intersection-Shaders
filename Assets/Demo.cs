using System;
using System.Runtime.InteropServices;
using UnityEngine;
using UnityEngine.Rendering;

[RequireComponent(typeof(Camera))]
[DisallowMultipleComponent]
public sealed class Demo : MonoBehaviour
{
    [SerializeField] private RayTracingShader rayTracingShader;
    [SerializeField] private Shader demoShader;
    [Range(1, 12)] public int maxBounces = 12;
    [Range(1, 4096)] public int maxSamples = 1024;
    [Range(0.25f, 1f)] public float resolutionScale = 1f;
    [Range(0f, 0.1f)] public float aperture = 0.02f;
    [Min(0f)] public float skyExposure = 1f;
    [Min(64)] public int skyResolution = 512;

    [StructLayout(LayoutKind.Sequential)]
    private struct Aabb
    {
        public Vector3 min;
        public Vector3 max;

        public Aabb(Vector3 center, Vector3 extent)
        {
            min = center - extent;
            max = center + extent;
        }
    }

    private Camera mainCamera;
    private Material material;
    private RayTracingAccelerationStructure acceleration;
    private GraphicsBuffer aabbs;
    private GraphicsBuffer focusDistance;
    private RenderTexture accumulation;
    private Texture2D sky;
    private Vector2 orbit = new Vector2(.125f, .125f);
    private int sampleIndex;
    private int displayPass;
    private int skyPass;
    private int previousBounces;
    private float previousAperture;
    private float previousExposure;
    private bool ready;

    private void Reset()
    {
        demoShader = Shader.Find("Hidden/RayTracingPrimitives/Demo");
#if UNITY_EDITOR
        string scriptPath = UnityEditor.AssetDatabase.GetAssetPath(UnityEditor.MonoScript.FromMonoBehaviour(this));
        string folder = System.IO.Path.GetDirectoryName(scriptPath);
        rayTracingShader = UnityEditor.AssetDatabase.LoadAssetAtPath<RayTracingShader>(folder + "/Demo.raytrace");
#endif
    }

    private static Aabb Bounds(float x, float y, float z, float ex, float ey, float ez)
    {
        // A small margin avoids grazing-boundary precision issues.
        return new Aabb(new Vector3(x, y, z), new Vector3(ex, ey, ez) + Vector3.one * .002f);
    }

    private static Aabb[] CreateBounds()
    {
        // The ordering MUST match PrimitiveIndex()+1 in Demo.shader.
        return new[]
        {
            Bounds(0, 0, 0, 1000, .001f, 1000),           //  1: Plane
            Bounds(1, .25f, 0, .25f, .25f, .25f),        //  2: Box
            Bounds(0, .25f, 0, .25f, .25f, .25f),        //  3: Sphere
            Bounds(2, .3f, -1.95f, .18f, .28f, .13f),    //  4: Tilted cylinder
            Bounds(1, .3f, -2, .1f, .2f, .1f),          //  5: Cylinder
            Bounds(0, .25f, 1, .25f, .25f, .05f),        //  6: Torus (Z axis)
            Bounds(1.05f, .25f, -.95f, .25f, .25f, .25f),//  7: Capsule
            Bounds(2, .3f, .05f, .3f, .25f, .25f),       //  8: Capped cone
            Bounds(0, .25f, -2, .195f, .17f, .195f),     //  9: Rounded box
            Bounds(1, .275f, 1, .32f, .32f, .32f),      // 10: Goursat
            Bounds(-1, .3f, 0, .2f, .25f, .05f),        // 11: Ellipsoid
            Bounds(2, .3f, -.95f, .3f, .3f, .25f),      // 12: Rounded cone
            Bounds(-1, .3f, -2, .2f, .3f, .2f),         // 13: Rounded cone
            Bounds(1.93f, .295f, 1, .23f, .206f, .25f),// 14: Tetrahedron
            Bounds(-1, .275f, -1, .225f, .225f, .225f),  // 15: Fourth-power sphere
            Bounds(0, .25f, -1, .142f, .2f, .142f)      // 16: Rotated box
        };
    }

    private void OnEnable()
    {
        mainCamera = GetComponent<Camera>();
        if (GraphicsSettings.currentRenderPipeline != null || SystemInfo.graphicsDeviceType != GraphicsDeviceType.Direct3D12 || !SystemInfo.supportsRayTracingShaders)
        {
            Debug.LogError("Demo requires Unity Built-In Render Pipeline, Direct3D12 and a DXR-capable GPU.", this);
            enabled = false;
            return;
        }
        if (demoShader == null)
            demoShader = Shader.Find("Hidden/RayTracingPrimitives/Demo");
        if (rayTracingShader == null || demoShader == null)
        {
            Debug.LogError("Assign Demo.raytrace and Demo.shader in the Demo Inspector.", this);
            enabled = false;
            return;
        }
        try
        {
            material = new Material(demoShader);
            material.hideFlags = HideFlags.HideAndDontSave;
            displayPass = material.FindPass("Display");
            skyPass = material.FindPass("SkyPanorama");
            if (displayPass < 0 || skyPass < 0)
                throw new InvalidOperationException("The Demo shader is missing a required raster pass.");
            Aabb[] bounds = CreateBounds();
            aabbs = new GraphicsBuffer(GraphicsBuffer.Target.Structured, bounds.Length, 24);
            aabbs.SetData(bounds);
            focusDistance = new GraphicsBuffer(GraphicsBuffer.Target.Structured, 1, sizeof(float));

            var settings = new RayTracingAccelerationStructure.Settings();
            settings.managementMode = RayTracingAccelerationStructure.ManagementMode.Manual;
            settings.rayTracingModeMask = RayTracingAccelerationStructure.RayTracingModeMask.Everything;
            settings.layerMask = -1;
            acceleration = new RayTracingAccelerationStructure(settings);
            var config = new RayTracingAABBsInstanceConfig();
            config.aabbBuffer = aabbs;
            config.aabbCount = bounds.Length;
            config.aabbOffset = 0;
            config.material = material;
            config.opaqueMaterial = true;
            config.dynamicGeometry = false;
            config.mask = 0xff;
            config.layer = 0;
            acceleration.AddInstance(config, Matrix4x4.identity, 0);
            acceleration.Build();
            CaptureSky();
            sampleIndex = 0;
            ready = true;
        }
        catch (Exception exception)
        {
            Debug.LogException(exception, this);
            enabled = false;
        }
    }

    // Render the actual Built-In skybox and convert it to an ordinary HDR
    // Texture2D. Avoid binding a cube RenderTexture directly to DXR.
    private void CaptureSky()
    {
        if (sky != null)
            Destroy(sky);
        sky = null;
        int size = Mathf.Clamp(Mathf.NextPowerOfTwo(skyResolution), 64, 2048);
        RenderTexture cube = new RenderTexture(size, size, 24, RenderTextureFormat.ARGBHalf, RenderTextureReadWrite.Linear);
        cube.dimension = TextureDimension.Cube;
        cube.filterMode = FilterMode.Bilinear;
        cube.wrapMode = TextureWrapMode.Clamp;
        RenderTexture panorama = new RenderTexture(size * 2, size, 0, RenderTextureFormat.ARGBHalf, RenderTextureReadWrite.Linear);
        var go = new GameObject("Demo Sky Capture");
        go.hideFlags = HideFlags.HideAndDontSave;
        RenderTexture previousActive = RenderTexture.active;
        bool previousSrgbWrite = GL.sRGBWrite;
        try
        {
            if (!cube.Create() || !panorama.Create())
                throw new InvalidOperationException("Could not allocate the skybox render textures.");
            Camera capture = go.AddComponent<Camera>();
            capture.enabled = false;
            capture.clearFlags = CameraClearFlags.Skybox;
            capture.cullingMask = 0;
            capture.allowHDR = true;
            capture.allowMSAA = false;
            capture.backgroundColor = mainCamera.backgroundColor;
            if (!capture.RenderToCubemap(cube))
                throw new InvalidOperationException("Could not capture the Unity skybox.");
            material.SetTexture("_DemoSkyCube", cube);
            GL.sRGBWrite = false;
            Graphics.Blit(null, panorama, material, skyPass);
            sky = new Texture2D(panorama.width, panorama.height, TextureFormat.RGBAHalf, false, true);
            sky.name = "Demo HDR Sky Panorama";
            sky.hideFlags = HideFlags.HideAndDontSave;
            sky.filterMode = FilterMode.Bilinear;
            sky.wrapModeU = TextureWrapMode.Repeat;
            sky.wrapModeV = TextureWrapMode.Clamp;
            RenderTexture.active = panorama;
            sky.ReadPixels(new Rect(0, 0, panorama.width, panorama.height), 0, 0, false);
            sky.Apply(false, true);
        }
        finally
        {
            RenderTexture.active = previousActive;
            GL.sRGBWrite = previousSrgbWrite;
            material.SetTexture("_DemoSkyCube", null);
            ReleaseTexture(ref cube);
            ReleaseTexture(ref panorama);
            Destroy(go);
        }
        sampleIndex = 0;
    }

    private void Update()
    {
        // Shadertoy-style absolute mouse position, with the old Input Manager.
        // Drag LMB to orbit and change elevation; release to accumulate samples.
        if (!Input.GetMouseButton(0) || Screen.width == 0 || Screen.height == 0)
            return;
        Vector3 mouse = Input.mousePosition;
        Vector2 next = new Vector2(Mathf.Clamp01(mouse.x / Screen.width) - .5f, Mathf.Clamp01(mouse.y / Screen.height) - .5f);
        if (next == orbit)
            return;
        orbit = next;
        sampleIndex = 0;
    }

    private void EnsureAccumulation(int width, int height)
    {
        if (accumulation != null && accumulation.IsCreated() && accumulation.width == width && accumulation.height == height)
            return;
        ReleaseTexture(ref accumulation);
        accumulation = new RenderTexture(width, height, 0, RenderTextureFormat.ARGBFloat, RenderTextureReadWrite.Linear);
        accumulation.name = "Demo Progressive Accumulation";
        accumulation.enableRandomWrite = true;
        accumulation.filterMode = FilterMode.Bilinear;
        accumulation.wrapMode = TextureWrapMode.Clamp;
        accumulation.hideFlags = HideFlags.HideAndDontSave;
        accumulation.Create();
        sampleIndex = 0;
    }

    private void OnRenderImage(RenderTexture source, RenderTexture destination)
    {
        if (!ready)
        {
            Graphics.Blit(source, destination);
            return;
        }
        int width = Mathf.Max(1, Mathf.RoundToInt(source.width * resolutionScale));
        int height = Mathf.Max(1, Mathf.RoundToInt(source.height * resolutionScale));
        EnsureAccumulation(width, height);
        if (previousBounces != maxBounces || previousAperture != aperture || previousExposure != skyExposure)
            sampleIndex = 0;
        previousBounces = maxBounces;
        previousAperture = aperture;
        previousExposure = skyExposure;
        if (sampleIndex < maxSamples)
        {
            rayTracingShader.SetShaderPass("PrimitivesDXR");
            rayTracingShader.SetAccelerationStructure("_Scene", acceleration);
            rayTracingShader.SetBuffer("_FocusDistance", focusDistance);
            rayTracingShader.SetTexture("_Accumulation", accumulation);
            rayTracingShader.SetTexture("_DemoSkyTexture", sky);
            rayTracingShader.SetVector("_Orbit", new Vector4(orbit.x, orbit.y, 0, 0));
            rayTracingShader.SetInt("_MaxBounces", maxBounces);
            rayTracingShader.SetInt("_SampleIndex", sampleIndex);
            rayTracingShader.SetFloat("_Aperture", aperture);
            rayTracingShader.SetFloat("_SkyExposure", skyExposure);
            if (sampleIndex == 0)
            {
                rayTracingShader.SetInt("_FocusOnly", 1);
                rayTracingShader.Dispatch("RayGenMain", 1, 1, 1, mainCamera);
            }
            rayTracingShader.SetInt("_FocusOnly", 0);
            rayTracingShader.SetTexture("_DemoSkyTexture", sky);
            rayTracingShader.Dispatch("RayGenMain", width, height, 1, mainCamera);
            sampleIndex++;
        }
        bool previousSrgbWrite = GL.sRGBWrite;
        GL.sRGBWrite = QualitySettings.activeColorSpace == ColorSpace.Linear && (destination == null || destination.sRGB);
        Graphics.Blit(accumulation, destination, material, displayPass);
        GL.sRGBWrite = previousSrgbWrite;
    }

    [ContextMenu("Reset Accumulation")]
    public void ResetAccumulation()
    {
        sampleIndex = 0;
    }

    [ContextMenu("Recapture Skybox")]
    public void RecaptureSkybox()
    {
        if (ready)
            CaptureSky();
    }

    private static void ReleaseTexture(ref RenderTexture texture)
    {
        if (texture == null)
            return;
        texture.Release();
        Destroy(texture);
        texture = null;
    }

    private void OnDisable()
    {
        ready = false;
        acceleration?.Dispose();
        acceleration = null;
        aabbs?.Dispose();
        aabbs = null;
        focusDistance?.Dispose();
        focusDistance = null;
        ReleaseTexture(ref accumulation);
        if (sky != null)
            Destroy(sky);
        sky = null;
        if (material != null)
            Destroy(material);
        material = null;
    }
}