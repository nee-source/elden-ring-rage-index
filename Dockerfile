# Image for the pipeline steps (ingestion + transform + checks). The orchestrator
# runs the same image, one step per task.
FROM python:3.13-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY ingestion/ ingestion/
COPY transform/ transform/
COPY sql/ sql/
COPY seeds/ seeds/

# Kestra starts the container in its own working directory, so tell Python where the code is
ENV PYTHONPATH=/app
# the service account key is mounted here at run time (never baked into the image)
ENV GOOGLE_APPLICATION_CREDENTIALS=/secrets/gcp-key.json
# no CMD: docker-compose (and the orchestrator) says which step to run
