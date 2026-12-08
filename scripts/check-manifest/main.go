// Checks module.yaml with Prusa Connect's own manifest reader, so a refusal
// shows up in the build and not as a silently missing update on the server.
package main

import (
	"fmt"
	"os"

	"github.com/prusa3d/prusa-connect/sdk/manifest"
	"gopkg.in/yaml.v3"
)

func main() {
	document, err := os.ReadFile(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}

	if _, err := manifest.Parse("module.yaml", document, yaml.Unmarshal); err != nil {
		fmt.Fprintln(os.Stderr, "module.yaml is refused by Prusa Connect:", err)
		os.Exit(1)
	}

	fmt.Println("module.yaml accepted")
}
