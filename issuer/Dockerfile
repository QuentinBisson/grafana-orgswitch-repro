FROM golang:1.22-alpine AS build
WORKDIR /src
COPY go.mod ./
COPY main.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /issuer .

FROM alpine:3.19
COPY --from=build /issuer /issuer
EXPOSE 8080
ENTRYPOINT ["/issuer"]
