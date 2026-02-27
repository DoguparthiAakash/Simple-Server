package api

import (
	"context"
	"log"
	"net/http"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/trace"
)

/**
 * Advanced Observability Middleware
 * 
 * Integrates OpenTelemetry for distributed tracing and 
 * performance analytics across cluster-wide requests.
 */

var tracer = otel.Tracer("simple-server-api")

func (api *API) observabilityMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		
		// Start a new trace span
		ctx, span := tracer.Start(r.Context(), r.Method+" "+r.URL.Path)
		defer span.End()

		// Inject metadata
		span.SetAttributes(
			attribute.String("http.method", r.Method),
			attribute.String("http.url", r.URL.String()),
			attribute.String("client.ip", r.RemoteAddr),
		)

		// Call next handler with tracing context
		next.ServeHTTP(w, r.WithContext(ctx))

		duration := time.Since(start)
		log.Printf("TRACE [%s] %s %s took %v", span.SpanContext().TraceID(), r.Method, r.URL.Path, duration)
	})
}

func StartTracing() {
	log.Println("Initializing OpenTelemetry Tracing...")
	// In production, this would configure exporters (Jaeger/Zipkin/OTLP)
}
