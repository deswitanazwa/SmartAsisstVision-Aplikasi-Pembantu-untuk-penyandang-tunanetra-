from ultralytics import YOLO
from PIL import Image


class YOLOService:
    def __init__(self):
        self.model = YOLO("yolov8n.pt")

        # Pemetaan nama kelas COCO ke bahasa Indonesia.
        self.translations = {
            "person": "orang",
            "bicycle": "sepeda",
            "car": "mobil",
            "motorcycle": "sepeda motor",
            "airplane": "pesawat",
            "bus": "bus",
            "train": "kereta",
            "truck": "truk",
            "boat": "perahu",
            "traffic light": "lampu lalu lintas",
            "fire hydrant": "hidran",
            "stop sign": "rambu berhenti",
            "bench": "bangku",
            "bird": "burung",
            "cat": "kucing",
            "dog": "anjing",
            "horse": "kuda",
            "sheep": "domba",
            "cow": "sapi",
            "elephant": "gajah",
            "bear": "beruang",
            "zebra": "zebra",
            "giraffe": "jerapah",
            "backpack": "tas ransel",
            "umbrella": "payung",
            "handbag": "tas tangan",
            "tie": "dasi",
            "suitcase": "koper",
            "bottle": "botol",
            "wine glass": "gelas anggur",
            "cup": "cangkir",
            "fork": "garpu",
            "knife": "pisau",
            "spoon": "sendok",
            "bowl": "mangkuk",
            "banana": "pisang",
            "apple": "apel",
            "sandwich": "roti lapis",
            "orange": "jeruk",
            "broccoli": "brokoli",
            "carrot": "wortel",
            "hot dog": "hot dog",
            "pizza": "pizza",
            "donut": "donat",
            "cake": "kue",
            "chair": "kursi",
            "couch": "sofa",
            "potted plant": "tanaman dalam pot",
            "bed": "tempat tidur",
            "dining table": "meja makan",
            "toilet": "toilet",
            "tv": "televisi",
            "laptop": "laptop",
            "mouse": "mouse",
            "remote": "remote",
            "keyboard": "keyboard",
            "cell phone": "ponsel",
            "microwave": "microwave",
            "oven": "oven",
            "toaster": "pemanggang roti",
            "sink": "wastafel",
            "refrigerator": "kulkas",
            "book": "buku",
            "clock": "jam",
            "vase": "vas bunga",
            "scissors": "gunting",
            "teddy bear": "boneka beruang",
            "hair drier": "pengering rambut",
            "toothbrush": "sikat gigi"
        }

    def detect(self, image: Image.Image):
        results = self.model.predict(
            source=image,
            conf=0.40,
            verbose=False
        )

        detected_objects = []

        for result in results:
            for box in result.boxes:
                class_id = int(box.cls[0])
                confidence = float(box.conf[0])

                original_name = result.names[class_id]
                translated_name = self.translations.get(
                    original_name,
                    original_name
                )

                detected_objects.append({
                    "name": translated_name,
                    "class_name": original_name,
                    "confidence": round(confidence, 3)
                })

        # Hindari pengulangan nama objek dalam pengumuman.
        unique_objects = list(dict.fromkeys(
            item["name"] for item in detected_objects
        ))

        if unique_objects:
            announcement = (
                "Di sekitar kamera terdapat "
                + ", ".join(unique_objects)
                + "."
            )
        else:
            announcement = (
                "Belum ada objek yang berhasil dikenali."
            )

        return {
            "objects": detected_objects,
            "announcement": announcement
        }
