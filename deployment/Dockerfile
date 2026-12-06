FROM python:3.12-slim

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY requirements-cloud.txt ./
RUN pip install --no-cache-dir -r requirements-cloud.txt

COPY backend ./backend

ENV ENO_MODE=cloud \
    LLM_BACKEND=openai \
    STORAGE_DIR=/data/eno \
    PYTHONUNBUFFERED=1

RUN mkdir -p /data/eno

EXPOSE 8443

# Supply ENO_ADMIN_TOKEN (>=32 chars), LLM_BASE_URL, LLM_API_KEY, and LLM_MODEL_STANDARD at runtime.
ENTRYPOINT ["python", "-m", "backend.mobile.runtime", \
            "--state-dir", "/data/eno", \
            "--bind", "0.0.0.0", \
            "--admin-port", "8765", \
            "--device-port", "8443", \
            "--no-discovery"]
