# On-phone food recognition: SAM 2.1 segmentation + a fine-tuned dish classifier (ConvNeXt-Tiny)

**Goal.** Turn a plate photo into logged items with calories, fully offline, without the 3.5 GB vision-language model that strained the iPhone's memory.

## Pipeline on the phone (`ios/Buddy/FoodVision.swift`)

1. **Segment.**
   - SAM 2.1 tiny, Apple's Core ML export `apple/coreml-sam2.1-tiny` (Apache-2.0, FP16, 77 MB), encodes the photo once at 1024×1024.
   - A 6×6 grid of point prompts then goes through the light prompt encoder and mask decoder, and the best of the 3 masks is kept for each point.
   - Masks are kept only when the score is at least 0.7 and the mask is stable (SAM's stability score above 0.85, logits thresholded at ±1). They are de-duplicated by IoU and containment, with at most 8 food regions.
   - The plate is the largest near-elliptical mask, and its size gives the scale.
2. **Classify.** Each region's crop, padded by 12%, goes to the dish classifier (Core ML through Vision). Regions under 30% confidence are dropped as rims, hands or table. Same-dish regions are merged and counted as pieces.
3. **Nutrition.**
   - Each label maps to an INDB row (`ios/Buddy/food_classes.json`).
   - Five dishes INDB lacks (dabeli, jalebi, pani puri, vada pav, momos) carry approximate values marked "estimate (not in INDB)".
   - Chole bhature is split into chole and bhatura.
4. **Grams.**
   - With a plate: area on a 28 cm plate × dish-specific grams per cm², with a ±30% range.
   - Otherwise: piece count × piece weight, or a typical serving, with a ±35–45% range.
   - Below 50% confidence, the item says "not sure" and names the next guesses for one-tap correction.
5. **Fallback.** The Gemma vision model runs only if these models are missing or nothing is recognised.

The photo saved with the meal has the regions tinted, so the user sees what was measured. The models are loaded for one photo and released afterwards.

## Classifier training (`prepare.py`, `train.py`, `export.py`)

**Data.**
- [rajistics/indian_food_images](https://huggingface.co/datasets/rajistics/indian_food_images) (20 classes) and [bharat-raghunathan/indian-foods-dataset](https://huggingface.co/datasets/bharat-raghunathan/indian-foods-dataset) (15 classes, CC0), merged into 25 dishes: 10,576 images.
- The images stay on the training machine; they are not in this repo.
- The two sets overlap (both were collected from the web), so 463 validation and test images that duplicated another image were removed by perceptual hash.

**Models.**
- **Shipped: ConvNeXt-Tiny with DINOv3 weights** (`convnext_tiny.dinov3_lvd1689m`, timm, 28M parameters). DINOv3's self-supervised features transfer well to fine-grained classes such as dishes.
  - We tried DINOv3's ViT-S first, but its Core ML conversion fails (`dinov3_export_check.py`); the ConvNeXt converts cleanly.
  - Fine-tuned for 5 epochs with layer-wise learning-rate decay (0.8, AdamW at 2e-4), so early layers keep their pretrained features.
  - Trained at 176 px and tested at 224 px (FixRes: CNNs trained at a lower resolution do well at a higher one). This made training about 1.6× faster on the M1.
  - **122 dishes** (`prep122.py`): the 25 Indian dishes (all photos, same split) plus all 101 Food-101 classes, at 80 training and 10 validation photos per class from Food-101's train split and 50 test photos per class from its official test split. Burger, pizza, samosa and fried rice are in both sets and are merged.
- **25-dish ConvNeXt-Tiny**, 10 epochs at 224 px: the like-for-like comparison with MobileNetV4.
- **MobileNetV4-Conv-Medium** (timm, ImageNet-1k), designed for phone accelerators: the first model and the augmentation ablation. Fine-tuned at 224 px for 14 epochs, AdamW at 6e-4.
- All three use cosine decay with warm-up, label smoothing 0.1, an EMA of the weights and the same augmentation.

**Augmentation** (`--aug full`), chosen for what Buddy sees, a SAM crop of one item shot by a phone or glasses camera:
- random resized crop, 30–100% of the image (like a crop of one item);
- flips, ±20° rotation and perspective (camera angle over the plate);
- TrivialAugmentWide and colour jitter (restaurant and kitchen light, white balance);
- Gaussian blur (focus);
- downscale-then-upscale and JPEG re-compression at quality 30–90 (small glasses camera, compressed frames);
- random erasing (spoons, hands, other food);
- CutMix and MixUp.

The ablation `--aug basic` uses only crop and flip, with everything else the same.

**Export.** Core ML ML Program, FP16, iOS 17+, with ImageNet normalisation and softmax built in (`FoodClassifier.mlpackage`). The build compiles it with `xcrun coremlcompiler` into the app bundle. `export.py` checks that Core ML agrees with PyTorch on test images.

**Checks on a Mac:**
- `sam_check.py` runs the app's region rule in Python with Core ML, saving crops and an overlay.
- `sam_debug.py` prints every grid point's 3 masks.
- `vision_labels.swift` runs Apple's scene classifier on the crops (`swiftc -O -o vl vision_labels.swift`).
- `classify_crops.py` runs the dish classifier on them.
- `robustness.py` scores two trained models on degraded test photos.

## Results (`../../evals/food_classifier.json`)

**Models compared** (the same 1,574 held-out Indian photos; near-duplicates of training images removed):

| Model | Dishes it chooses from | Indian test top-1 | Indian test top-3 | Food-101 dishes (4,850 test photos) | Core ML size |
|---|---|---|---|---|---|
| MobileNetV4-Conv-Medium | 25 | 89.3% | 96.6% | n/a | 16 MB |
| ConvNeXt-Tiny (DINOv3), 25 dishes | 25 | **93.8%** | **98.1%** | n/a | 53 MB |
| **ConvNeXt-Tiny (DINOv3), 122 dishes (shipped)** | 122 | **92.2%** | 97.4% | **73.1%** | 53 MB |

- **What the 122-dish model costs and gains.** It loses 1.6 points on the Indian dishes against the 25-dish ConvNeXt, while choosing among almost 5 times as many dishes. It still beats the 25-way MobileNetV4. Over all 6,424 test photos: 77.8% top-1, 90.4% top-3.
- **Hardest Food-101 dishes** (from 80 training photos each): ravioli 32%, breakfast burrito 34%, foie gras 34%, ceviche 38%, filet mignon 38%.
- **Hardest Indian dishes for MobileNetV4:** kulfi 57%, kofta 70%, chapati and samosa 79%, idli 80%.
- **Core ML.** MobileNetV4's FP16 model matches PyTorch on 625 of 625 checked photos. ConvNeXt-Tiny's (122 dishes) agrees with PyTorch on 99.8% of 3,050 checked photos (25 per dish); the few differences are FP16 rounding on near-ties.
- **Together with the 3,096-dish matcher:** **91.0%** of Indian and **73.4%** of Food-101 test photos are named exactly right out of all 3,096 dishes, against 70.3% and 63.3% for the matcher alone. The rule, chosen on the 1,805 validation photos, is to trust the classifier when it is at least 30% sure. The test photos only show the classifier's own dishes, so this can't measure food outside the 122 (`../../evals/dish_matcher.json`).

**Camera degradations, ConvNeXt-Tiny vs MobileNetV4** (25 dishes, both with full augmentation; same 1,574 test photos and the same seeded degradations). ConvNeXt-Tiny is better in every condition: clean 93.8% vs 89.3%, tight crop 88.4% vs 79.9%, 64 px 84.1% vs 76.9%, JPEG q15 92.7% vs 88.8%, blur 90.9% vs 85.1%, dim warm light 93.7% vs 88.3%, tilted 93.5% vs 89.5%, all combined 58.1% vs 47.5%.

**Augmentation ablation** (MobileNetV4, 25 dishes). Same model, data and schedule; only the augmentation differs. Top-1:

| Test photos | Full augmentation (shipped) | Crop + flip only |
|---|---|---|
| Clean | 89.3% | **91.0%** |
| Tight crop, 45–70% (like a SAM region) | **79.9%** | 76.4% |
| Low resolution (64 px) | **76.9%** | 60.6% |
| JPEG quality 15 | **88.8%** | 86.5% |
| Blur (radius 2) | **85.1%** | 72.3% |
| Dim, warm light | **88.3%** | 87.9% |
| Tilted 25° | 89.5% | **90.0%** |
| All of the above combined | **47.5%** | 22.2% |

Heavy augmentation costs 1.7 points on clean web photos. It gains 13–16 points on blurry or low-resolution crops and more than doubles accuracy when all the degradations are combined. The app sees small, compressed, badly lit crops of single items, so the shipped model is the augmented one.

**Field check on the organisers' two sample photos** (no ground-truth grams, so names and regions only):
- The first version of the region rule, the best of 3 masks per point, kept hands, a phone and the table, and missed the noodle bowl entirely.
- With clustering, the edge rule and Apple's food check:
  - Kept: the momo box and the noodle bowl.
  - Rejected: hands, mug, phone, tape, napkin and lids.
  - Named: momos, via Apple's "dumpling" label; the classifier alone said idli.
  - Not named: noodles are not among the 25 dishes. The classifier said biryani at 49%, which counts as unsure, so the app asks the open-vocabulary vision model.
