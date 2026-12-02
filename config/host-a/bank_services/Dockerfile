FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
 && edot-bootstrap --action=install
COPY app.py .
# EDOT Python auto-instrumentation (Flask, requests). Endpoint, API key and service name come from the environment.
CMD ["opentelemetry-instrument", "python", "app.py"]
