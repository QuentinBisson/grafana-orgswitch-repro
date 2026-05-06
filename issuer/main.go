package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"math/big"
	"net/http"
	"os"
	"strings"
	"time"
)

const kid = "issuer-1"

type jwk struct {
	Kty string `json:"kty"`
	Alg string `json:"alg"`
	Use string `json:"use"`
	Kid string `json:"kid"`
	N   string `json:"n"`
	E   string `json:"e"`
}

type jwks struct {
	Keys []jwk `json:"keys"`
}

func main() {
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		log.Fatal(err)
	}
	pub := &priv.PublicKey
	keys := jwks{Keys: []jwk{{
		Kty: "RSA",
		Alg: "RS256",
		Use: "sig",
		Kid: kid,
		N:   base64.RawURLEncoding.EncodeToString(pub.N.Bytes()),
		E:   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(pub.E)).Bytes()),
	}}}

	if out := os.Getenv("JWKS_OUT"); out != "" {
		buf, err := json.MarshalIndent(keys, "", "  ")
		if err != nil {
			log.Fatal(err)
		}
		if err := os.WriteFile(out, buf, 0o644); err != nil {
			log.Fatalf("write jwks: %v", err)
		}
		log.Printf("wrote JWKS to %s", out)
	}

	http.HandleFunc("/.well-known/jwks.json", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(keys)
	})

	http.HandleFunc("/token", func(w http.ResponseWriter, r *http.Request) {
		user := r.URL.Query().Get("user")
		groupsRaw := r.URL.Query().Get("groups")
		if user == "" || groupsRaw == "" {
			http.Error(w, "missing user or groups", http.StatusBadRequest)
			return
		}
		groups := strings.Split(groupsRaw, ",")
		for i := range groups {
			groups[i] = strings.TrimSpace(groups[i])
		}
		now := time.Now()
		claims := map[string]any{
			"sub":    user,
			"iss":    "issuer",
			"aud":    "grafana",
			"iat":    now.Unix(),
			"exp":    now.Add(1 * time.Hour).Unix(),
			"groups": groups,
		}
		token, err := signJWT(priv, kid, claims)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		fmt.Fprint(w, token)
	})

	log.Println("issuer listening on :8080")
	log.Fatal(http.ListenAndServe(":8080", nil))
}

func signJWT(key *rsa.PrivateKey, kid string, claims map[string]any) (string, error) {
	header := map[string]any{"alg": "RS256", "typ": "JWT", "kid": kid}
	hb, err := json.Marshal(header)
	if err != nil {
		return "", err
	}
	cb, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	input := base64.RawURLEncoding.EncodeToString(hb) + "." + base64.RawURLEncoding.EncodeToString(cb)
	sum := sha256.Sum256([]byte(input))
	sig, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
	if err != nil {
		return "", err
	}
	return input + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}
