FROM nginx:stable-alpine AS runtime
COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=6 \
  CMD wget -q -O /dev/null http://127.0.0.1/healthz || exit 1

FROM runtime AS prebuilt
COPY frontend/.artifacts/dist /usr/share/nginx/html

FROM node:24-bookworm-slim AS build
WORKDIR /workspace
COPY package.json package-lock.json ./
COPY frontend/package.json ./frontend/package.json
RUN npm ci
COPY frontend ./frontend
COPY backend/src/main/resources/seed/eval-history.json ./backend/src/main/resources/seed/eval-history.json
RUN npm run build

FROM runtime AS app
COPY --from=build /workspace/frontend/dist /usr/share/nginx/html
