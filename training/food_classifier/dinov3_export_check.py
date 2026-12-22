"""Before training: can DINOv3 (timm) be traced and converted to Core ML, and do the outputs match?
Tries ViT-S/16 with a fixed input size (positions precomputed) and the DINOv3-distilled ConvNeXt-Tiny."""
import sys, numpy as np, torch, timm, coremltools as ct
for name, kw in (("vit_small_patch16_dinov3.lvd1689m", {"dynamic_img_size": False, "img_size": 224}),
                 ("convnext_tiny.dinov3_lvd1689m", {})):
    try:
        m = timm.create_model(name, pretrained=True, num_classes=25, **kw).eval()
        x = torch.rand(1, 3, 224, 224)
        tr = torch.jit.trace(m, x)
        mlm = ct.convert(tr, inputs=[ct.TensorType(name="x", shape=x.shape)], compute_precision=ct.precision.FLOAT16,
                         minimum_deployment_target=ct.target.iOS17, convert_to="mlprogram")
        a = m(x).detach().numpy(); b = list(mlm.predict({"x": x.numpy()}).values())[0]
        print("OK", name, "params(M)", round(sum(p.numel() for p in m.parameters()) / 1e6, 1),
              "max abs diff", round(float(np.abs(a - b).max()), 4), "argmax same", int(a.argmax()) == int(b.argmax()), flush=True)
    except Exception as e:
        print("FAIL", name, type(e).__name__, str(e)[:200], flush=True)
