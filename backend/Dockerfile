FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 \
    NUTRILIN_DATA_DIR=/data NUTRILIN_HOST=0.0.0.0 NUTRILIN_PORT=8420
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app ./app
COPY manage.py ./
EXPOSE 8420
HEALTHCHECK --interval=30s --timeout=5s CMD python -c "import urllib.request as u;u.urlopen('http://127.0.0.1:8420/api/v1/health',timeout=4)"
CMD ["python", "manage.py", "run"]
