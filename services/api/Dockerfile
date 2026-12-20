FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/api ./cmd/api

FROM alpine:3.22
RUN adduser -D -H -u 10001 app
WORKDIR /app
COPY --from=build /out/api /app/api
COPY --from=build /src/release-manifest.json /app/release-manifest.json
USER app
EXPOSE 8080
ENTRYPOINT ["/app/api"]
