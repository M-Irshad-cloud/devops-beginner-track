FROM python:3.12-slim
LABEL org.opencontainers.image.source="https://github.com/M-Irshad-cloud/devops-beginner-track"
WORKDIR /app
# Pick up Debian security fixes that the base image has not been rebuilt with yet
RUN export DEBIAN_FRONTEND=noninteractive \
 && apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py .
RUN useradd --system --no-create-home --uid 10001 app
USER 10001
EXPOSE 5000
CMD ["gunicorn", "--bind", "0.0.0.0:5000", "app:app"]
