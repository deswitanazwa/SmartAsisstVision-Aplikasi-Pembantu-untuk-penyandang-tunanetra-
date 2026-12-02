
from io import BytesIO

from fastapi import FastAPI, UploadFile, File, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from PIL import Image
import pytesseract

from services.yolo_service import YOLOService
from services.ocr_service import OCRService

app = FastAPI(
    title="SmartAssist Vision API",
    description="Backend OCR dan object detection untuk SmartAssist Vision",
    version="1.0.0"
)

# CORS sementara dibuka untuk memudahkan pengujian.
# Untuk produksi, batasi origin sesuai kebutuhan.
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Muat layanan satu kali saat aplikasi dimulai.
yolo_service = YOLOService()
ocr_service = OCRService()


def load_image(file_bytes: bytes):
    try:
        image = Image.open(BytesIO(file_bytes))
        return image.convert("RGB")
    except Exception:
        raise HTTPException(
            status_code=400,
            detail="File bukan gambar yang valid."
        )


@app.get("/")
def home():
    return {
        "message": "SmartAssist Vision API berjalan.",
        "endpoints": ["/detect", "/ocr"]
    }


@app.get("/health")
def health():
    return {
        "status": "ok",
        "service": "SmartAssist Vision API"
    }


@app.post("/detect")
async def detect_objects(file: UploadFile = File(...)):
    if not file.content_type or not file.content_type.startswith("image/"):
        raise HTTPException(
            status_code=400,
            detail="Silakan unggah file gambar."
        )

    image = load_image(await file.read())
    result = yolo_service.detect(image)

    return {
        "success": True,
        "mode": "object_detection",
        "result": result
    }


@app.post("/ocr")
async def read_text(file: UploadFile = File(...)):
    if not file.content_type or not file.content_type.startswith("image/"):
        raise HTTPException(
            status_code=400,
            detail="Silakan unggah file gambar."
        )

    image = load_image(await file.read())

    try:
        result = ocr_service.read_text(image)
    except pytesseract.TesseractNotFoundError:
        raise HTTPException(
            status_code=500,
            detail="Mesin Tesseract OCR belum terpasang atau belum terdaftar di PATH."
        )
    except Exception as error:
        raise HTTPException(
            status_code=500,
            detail=f"Terjadi kesalahan OCR: {str(error)}"
        )

    return {
        "success": True,
        "mode": "ocr",
        "result": result
    }


@app.post("/guide")
async def guide_camera(file: UploadFile = File(...)):
    try:
        contents = await file.read()

        if not contents:
            raise HTTPException(
                status_code=400,
                detail="Gambar yang dikirim kosong."
            )

        try:
            image = Image.open(BytesIO(contents)).convert("RGB")
        except Exception:
            raise HTTPException(
                status_code=400,
                detail="Format gambar tidak valid."
            )

        result = ocr_service.analyze_guidance(image)

        return {
            "status": "success",
            "result": result
        }

    except HTTPException:
        raise

    except Exception as e:
        raise HTTPException(
            status_code=500,
            detail=str(e)
        )

if __name__ == "__main__":
    import uvicorn
    uvicorn.run("main:app", host="0.0.0.0", port=8000, reload=True)