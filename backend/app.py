
import os
import tempfile
import base64
import ipaddress
from urllib.parse import urlencode
from urllib.request import urlopen

import requests
from flask import Flask, request, jsonify
from flask_cors import CORS

app = Flask(__name__)
CORS(app)

API_KEY = os.getenv("ROBOFLOW_API_KEY").strip()

WORKSPACE = "vaibhavsnair2013-gmail-com"
WORKFLOW = "ai-pest-detector-k8rna-3-yolo26n-t2-vai-pest-detector-k8rna-3-yolo26n-t2-logic"

NODEMCU_IP = os.getenv("NODEMCU_IP", "192.168.137.178").strip()

ROBOFLOW_URL = (
    f"https://serverless.roboflow.com/"
    f"{WORKSPACE}/workflows/{WORKFLOW}"
)


@app.get("/")
def home():
    return jsonify({
        "status": "online",
        "service": "PestGuard"
    })


@app.get("/health")
def health():
    return jsonify({
        "status": "online",
        "service": "PestGuard",
        "api_configured": bool(API_KEY),
        "hardware_ip": NODEMCU_IP
    })


@app.get("/hardware/status")
def hardware_status():
    try:
        url = f"http://{NODEMCU_IP}/"
        with urlopen(url, timeout=3) as response:
            return jsonify({
                "connected": True,
                "ip": NODEMCU_IP,
                "message": response.read().decode(
                    "utf-8", errors="replace"
                )
            })
    except Exception as error:
        return jsonify({
            "connected": False,
            "ip": NODEMCU_IP,
            "error": str(error)
        })


@app.post("/hardware/config")
def hardware_config():
    global NODEMCU_IP

    data = request.get_json(silent=True) or {}
    new_ip = str(data.get("ip", "")).strip()

    try:
        NODEMCU_IP = str(ipaddress.ip_address(new_ip))
        return jsonify({
            "success": True,
            "ip": NODEMCU_IP
        })
    except ValueError:
        return jsonify({
            "success": False,
            "error": "Enter a valid IP address."
        }), 400


def run_roboflow(image_path):
    with open(image_path, "rb") as image_file:
        encoded = base64.b64encode(
            image_file.read()
        ).decode("utf-8")

    payload = {
        "api_key": API_KEY,
        "inputs": {
            "image": {
                "type": "base64",
                "value": encoded
            }
        }
    }

    response = requests.post(
        ROBOFLOW_URL,
        json=payload,
        timeout=120
    )
    response.raise_for_status()
    return response.json()


def find_predictions(data):
    found = []

    def walk(item):
        if isinstance(item, dict):
            label = (
                item.get("class")
                or item.get("class_name")
                or item.get("label")
            )

            if label:
                try:
                    confidence = float(
                        item.get("confidence", 0)
                    )
                    found.append({
                        "class": str(label),
                        "confidence": confidence
                    })
                except (TypeError, ValueError):
                    pass

            for value in item.values():
                walk(value)

        elif isinstance(item, list):
            for value in item:
                walk(value)

    walk(data)

    unique = {}
    for item in found:
        key = (
            item["class"],
            item["confidence"]
        )
        unique[key] = item

    return list(unique.values())


def send_to_hardware(detected, pest="None", confidence=0):
    params = urlencode({
        "detected": "1" if detected else "0",
        "pest": pest,
        "confidence": confidence
    })

    url = f"http://{NODEMCU_IP}/update?{params}"

    try:
        with urlopen(url, timeout=5) as response:
            message = response.read().decode(
                "utf-8", errors="replace"
            )

        return {
            "sent": True,
            "message": message,
            "ip": NODEMCU_IP
        }

    except Exception as error:
        app.logger.warning(
            "Hardware connection failed: %s", error
        )
        return {
            "sent": False,
            "error": str(error),
            "ip": NODEMCU_IP
        }


@app.post("/detect")
def detect():
    if not API_KEY:
        return jsonify({
            "success": False,
            "error": "ROBOFLOW_API_KEY is missing."
        }), 500

    if "image" not in request.files:
        return jsonify({
            "success": False,
            "error": "No image uploaded."
        }), 400

    uploaded = request.files["image"]

    if not uploaded.filename:
        return jsonify({
            "success": False,
            "error": "No image selected."
        }), 400

    temp_path = None

    try:
        suffix = os.path.splitext(
            uploaded.filename
        )[1] or ".jpg"

        with tempfile.NamedTemporaryFile(
            delete=False,
            suffix=suffix
        ) as temp:
            uploaded.save(temp)
            temp_path = temp.name

        result = run_roboflow(temp_path)
        predictions = find_predictions(result)

        if predictions:
            best = max(
                predictions,
                key=lambda item: item["confidence"]
            )

            pest = best["class"]
            confidence = best["confidence"]

            if confidence <= 1:
                confidence *= 100

            confidence = round(confidence, 1)
            detected = True
        else:
            pest = "None"
            confidence = 0
            detected = False

        hardware = send_to_hardware(
            detected,
            pest,
            confidence
        )

        return jsonify({
            "success": True,
            "pest": pest,
            "confidence": confidence,
            "detected": detected,
            "predictions": predictions,
            "result": result,
            "hardware": hardware
        })

    except requests.exceptions.HTTPError as error:
        app.logger.exception("Roboflow HTTP error")
        return jsonify({
            "success": False,
            "error": "Roboflow rejected the request. Check API key and workflow.",
            "details": str(error)
        }), 502

    except Exception as error:
        app.logger.exception("Detection failed")
        return jsonify({
            "success": False,
            "error": "Detection failed.",
            "details": str(error)
        }), 502

    finally:
        if temp_path and os.path.exists(temp_path):
            os.remove(temp_path)


if __name__ == "__main__":
    app.run(
        host="0.0.0.0",
        port=5000,
        debug=False
    )
