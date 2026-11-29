FROM python:3.13-slim-bookworm

ARG ANKI_VERSION=26.9.3
RUN pip install --no-cache-dir "anki==${ANKI_VERSION}" \
    && useradd --uid 1000 --create-home anki

ENV SYNC_BASE=/anki_data \
    SYNC_HOST=0.0.0.0 \
    SYNC_PORT=8080

USER anki
EXPOSE 8080
CMD ["python", "-m", "anki.syncserver"]
