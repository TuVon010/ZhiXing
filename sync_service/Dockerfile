FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && useradd --system --uid 10001 zhixing
COPY __init__.py api.py models.py store.py /app/sync_service/
USER zhixing
EXPOSE 8765
CMD ["uvicorn", "sync_service.api:create_app", "--factory", "--host", "0.0.0.0", "--port", "8765"]
