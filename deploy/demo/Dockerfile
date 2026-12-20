FROM python:3.14-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 \
    DEMO_MODE=1 NUTRILIN_HOST=0.0.0.0 \
    NUTRILIN_COOKIE_SECURE=1 HOME=/home/nutrilin

RUN useradd --create-home --uid 1000 nutrilin
WORKDIR /app
COPY backend/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY backend/manage.py .
COPY backend/app/ ./app/

USER nutrilin
EXPOSE 7860
CMD ["python", "manage.py", "run"]
