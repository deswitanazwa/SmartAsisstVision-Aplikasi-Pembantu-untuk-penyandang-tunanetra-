import os
import re
import cv2
import torch
import easyocr
import numpy as np
from PIL import Image
from ultralytics import YOLO


class OCRService:
    def __init__(self):
        candidate_paths = [
            "best.pt",
            os.path.join("models", "best.pt"),
            os.path.join("model", "best.pt"),
        ]
        model_path = next(
            (path for path in candidate_paths if os.path.exists(path)),
            None
        )

        self.roi_model = YOLO(model_path) if model_path else None
        if model_path:
            print(f"[OCRService] Model ROI YOLO dimuat dari: {model_path}")
        else:
            print("[OCRService] Peringatan: best.pt tidak ditemukan, menggunakan mode gambar penuh.")

        use_gpu = torch.cuda.is_available()
        print(f"[OCRService] Memuat EasyOCR (GPU={use_gpu})...")
        self.reader = easyocr.Reader(["id", "en"], gpu=use_gpu)
        print("[OCRService] EasyOCR siap digunakan.")

        # Pemetaan status deteksi ke instruksi suara utama (TTS)
        self.GUIDANCE_MESSAGES = {
            "NO_TEXT": "Arahkan kamera ke bagian depan kemasan.",
            "BLURRY": "Gambar kurang fokus. Tahan posisi kamera agar lebih stabil.",
            "CROPPED": "Geser kamera perlahan untuk menangkap seluruh tulisan.",
            "TOO_SMALL": "Dekatkan kamera ke kemasan.",
            "READY": "Teks berhasil ditemukan. Tahan posisi kamera.",
            "OCR_FAILED": "Tulisan belum terbaca jelas. Coba atur jarak atau pencahayaan.",
        }

    def _merge_line_boxes(self, boxes):
        """
        Menggabungkan kotak kata (word-level) dari dataset Food Packaging
        yang sejajar secara horizontal menjadi kotak per baris kalimat.
        """
        if not boxes:
            return []

        sorted_boxes = sorted(boxes, key=lambda b: (b[1], b[0]))
        merged = []

        for x1, y1, x2, y2, conf in sorted_boxes:
            h = max(1, y2 - y1)
            cy = (y1 + y2) / 2.0
            placed = False

            for i, (mx1, my1, mx2, my2, mconf) in enumerate(merged):
                mh = max(1, my2 - my1)
                mcy = (my1 + my2) / 2.0

                same_line = abs(cy - mcy) <= 0.55 * max(h, mh)
                close_horizontally = (
                    (x1 - mx2) <= 1.8 * max(h, mh)
                    and (mx1 - x2) <= 1.8 * max(h, mh)
                )

                if same_line and close_horizontally:
                    merged[i] = (
                        min(mx1, x1),
                        min(my1, y1),
                        max(mx2, x2),
                        max(my2, y2),
                        max(mconf, conf),
                    )
                    placed = True
                    break

            if not placed:
                merged.append((x1, y1, x2, y2, conf))

        merged.sort(key=lambda b: (b[1] // 30, b[0]))
        return merged

    def _detect_boxes(self, image_bgr: np.ndarray, conf_thresh: float = 0.35):
        """
        Menjalankan deteksi YOLOv8 dan mengembalikan kotak per baris beserta
        koordinat ternormalisasi (0.0 - 1.0) untuk validasi visual di Flutter.
        """
        if self.roi_model is None:
            return [], []

        h, w, _ = image_bgr.shape
        results = self.roi_model.predict(
            source=image_bgr,
            conf=conf_thresh,
            iou=0.45,
            verbose=False
        )

        raw_boxes = []
        for result in results:
            for box in result.boxes:
                x1, y1, x2, y2 = map(int, box.xyxy[0].tolist())
                conf = float(box.conf[0])

                if (x2 - x1) < 12 or (y2 - y1) < 10:
                    continue
                raw_boxes.append((x1, y1, x2, y2, conf))

        line_boxes = self._merge_line_boxes(raw_boxes)

        normalized_boxes = []
        for x1, y1, x2, y2, conf in line_boxes:
            normalized_boxes.append({
                "x1": round(x1 / w, 4),
                "y1": round(y1 / h, 4),
                "x2": round(x2 / w, 4),
                "y2": round(y2 / h, 4),
                "conf": round(conf, 2)
            })

        return line_boxes, normalized_boxes

    def _evaluate_detection_state(self, image_bgr: np.ndarray, line_boxes):
        """
        Menganalisis ketajaman gambar, posisi tepi, dan ukuran bounding box
        untuk menentukan status panduan aksesibilitas.
        """
        h, w, _ = image_bgr.shape
        frame_area = float(max(1, h * w))

        # 1. Cek apakah ada teks yang terdeteksi YOLO
        if not line_boxes:
            return "NO_TEXT", {
                "box_count": 0,
                "blur_score": 0.0,
                "area_ratio": 0.0,
                "max_height_ratio": 0.0,
            }

        # 2. Cek ketajaman gambar menggunakan Laplacian Variance
        gray = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2GRAY)
        blur_score = float(cv2.Laplacian(gray, cv2.CV_64F).var())

        # Hitung metrik geometris bounding box
        margin_x = 0.025 * w
        margin_y = 0.025 * h
        edge_touches = 0
        total_box_area = 0.0
        max_height_ratio = 0.0

        for x1, y1, x2, y2, _ in line_boxes:
            bw = max(1, x2 - x1)
            bh = max(1, y2 - y1)
            total_box_area += (bw * bh)
            max_height_ratio = max(max_height_ratio, bh / h)

            if (
                x1 <= margin_x
                or y1 <= margin_y
                or x2 >= (w - margin_x)
                or y2 >= (h - margin_y)
            ):
                edge_touches += 1

        area_ratio = total_box_area / frame_area

        metrics = {
            "box_count": len(line_boxes),
            "blur_score": round(blur_score, 2),
            "area_ratio": round(area_ratio, 4),
            "max_height_ratio": round(max_height_ratio, 4),
            "edge_touches": edge_touches,
        }

        # 3. Urutan prioritas evaluasi kondisi
        # a) Gambar terlalu buram/goyang
        if blur_score < 55.0:
            return "BLURRY", metrics

        # b) Teks terpotong di pinggir bingkai kamera
        if edge_touches >= 2 or (len(line_boxes) == 1 and edge_touches == 1 and area_ratio > 0.12):
            return "CROPPED", metrics

        # c) Teks terdeteksi tetapi ukurannya terlalu kecil / kamera terlalu jauh
        if max_height_ratio < 0.032 and area_ratio < 0.025:
            return "TOO_SMALL", metrics

        # d) Semua kriteria terpenuhi -> siap diekstrak OCR
        return "READY", metrics

    def analyze_guidance(self, image: Image.Image):
        """
        Endpoint cepat (hanya YOLOv8 + OpenCV tanpa EasyOCR) untuk memandu
        pengguna tunanetra mengarahkan kamera secara real-time.
        """
        image_bgr = cv2.cvtColor(np.array(image), cv2.COLOR_RGB2BGR)
        line_boxes, normalized_boxes = self._detect_boxes(image_bgr, conf_thresh=0.35)
        state, metrics = self._evaluate_detection_state(image_bgr, line_boxes)

        return {
            "state": state,
            "guidance_text": self.GUIDANCE_MESSAGES[state],
            "ready_to_capture": state == "READY",
            "boxes": normalized_boxes,
            "metrics": metrics,
        }

    def _preprocess_roi(self, bgr_img: np.ndarray) -> np.ndarray:
        h, w, _ = bgr_img.shape

        if w < 360:
            scale = 360.0 / max(1, w)
            bgr_img = cv2.resize(bgr_img, None, fx=scale, fy=scale, interpolation=cv2.INTER_CUBIC)
        elif w > 1000:
            scale = 1000.0 / w
            bgr_img = cv2.resize(bgr_img, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)

        lab = cv2.cvtColor(bgr_img, cv2.COLOR_BGR2LAB)
        l_channel, a_channel, b_channel = cv2.split(lab)
        clahe = cv2.createCLAHE(clipLimit=1.8, tileGridSize=(8, 8))
        l_enhanced = clahe.apply(l_channel)
        enhanced_bgr = cv2.cvtColor(cv2.merge((l_enhanced, a_channel, b_channel)), cv2.COLOR_LAB2BGR)

        blurred = cv2.GaussianBlur(enhanced_bgr, (0, 0), sigmaX=1.2)
        sharpened = cv2.addWeighted(enhanced_bgr, 1.4, blurred, -0.4, 0)
        return sharpened

    def _clean_text(self, text: str) -> str:
        cleaned = re.sub(r"[^a-zA-Z0-9\s.,:/%\-&]", "", text).strip()
        return re.sub(r"\s+", " ", cleaned)

    def _run_easyocr(self, processed_bgr: np.ndarray, min_conf: float = 0.40) -> str:
        results = self.reader.readtext(processed_bgr, detail=1, paragraph=False)
        valid_segments = []

        for _, text, conf in results:
            if conf >= min_conf:
                cleaned = self._clean_text(text)
                if sum(c.isalnum() for c in cleaned) >= 2:
                    valid_segments.append(cleaned)

        return " ".join(valid_segments).strip()

    def read_text(self, image: Image.Image):
        """
        Pipeline penuh: Evaluasi kondisi -> Potong ROI YOLO -> OpenCV -> EasyOCR.
        """
        image_bgr = cv2.cvtColor(np.array(image), cv2.COLOR_RGB2BGR)
        h, w, _ = image_bgr.shape

        line_boxes, normalized_boxes = self._detect_boxes(image_bgr, conf_thresh=0.35)
        state, metrics = self._evaluate_detection_state(image_bgr, line_boxes)
        roi_detected = len(line_boxes) > 0
        extracted_texts = []

        if roi_detected:
            pad = 8
            for x1, y1, x2, y2, _ in line_boxes:
                cx1 = max(0, x1 - pad)
                cy1 = max(0, y1 - pad)
                cx2 = min(w, x2 + pad)
                cy2 = min(h, y2 + pad)
                if cx2 > cx1 and cy2 > cy1:
                    crop = image_bgr[cy1:cy2, cx1:cx2]
                    processed_crop = self._preprocess_roi(crop)
                    text = self._run_easyocr(processed_crop, min_conf=0.40)
                    if text:
                        extracted_texts.append(text)

        final_text = ". ".join(extracted_texts).strip()

        # Cadangan: jika potongan ROI kosong, coba baca bingkai penuh
        if not final_text:
            processed_full = self._preprocess_roi(image_bgr)
            final_text = self._run_easyocr(processed_full, min_conf=0.45)
            roi_detected = False

        if final_text:
            final_state = "OCR_SUCCESS"
            guidance = f"Teks berhasil dikenali. {final_text}"
        else:
            final_state = state if state != "READY" else "OCR_FAILED"
            guidance = self.GUIDANCE_MESSAGES.get(
                final_state,
                self.GUIDANCE_MESSAGES["OCR_FAILED"]
            )

        print(f"[OCRService] State={final_state} | Boxes={len(normalized_boxes)} | Hasil: {repr(final_text)}")

        return {
            "state": final_state,
            "text": final_text,
            "guidance_text": guidance,
            "roi_detected": roi_detected,
            "boxes": normalized_boxes,
            "metrics": metrics,
            "message": final_text if final_text else guidance,
        }