package agents

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"time"
)

type modelChoice struct {
	Value string `json:"value"`
	Name  string `json:"name"`
}

type chatSelect struct {
	ID       string        `json:"id"`
	Category string        `json:"category"`
	Name     string        `json:"name"`
	Current  string        `json:"currentValue"`
	Choices  []modelChoice `json:"choices"`
}

func (option chatSelect) currentName() string {
	if index := slices.IndexFunc(option.Choices, func(choice modelChoice) bool { return choice.Value == option.Current }); index >= 0 {
		return option.Choices[index].Name
	}
	return option.Current
}

type chatSettings struct {
	model     chatSelect
	controls  []chatSelect
	fixedMode bool
}

func (settings *chatSettings) update(options []json.RawMessage) {
	next := readChatSettings(options)
	next.fixedMode = settings.fixedMode
	if next.fixedMode {
		next.controls = slices.DeleteFunc(next.controls, func(option chatSelect) bool { return option.Category == "mode" })
	}
	*settings = next
}

func readChatSettings(options []json.RawMessage) chatSettings {
	var settings chatSettings
	for _, option := range options {
		var config struct {
			chatSelect
			Type    string `json:"type"`
			Options []struct {
				modelChoice
				Options []modelChoice `json:"options"`
			} `json:"options"`
		}
		if json.Unmarshal(option, &config) != nil || config.Type != "select" || config.ID == "" {
			continue
		}
		switch config.Category {
		case "model", "mode", "thought_level":
		default:
			continue
		}
		for _, choice := range config.Options {
			if choice.Value != "" {
				config.Choices = append(config.Choices, choice.modelChoice)
			}
			config.Choices = append(config.Choices, choice.Options...)
		}
		if len(config.Choices) == 0 {
			continue
		}
		if config.Category == "model" {
			if settings.model.ID == "" {
				settings.model = config.chatSelect
			}
		} else {
			settings.controls = append(settings.controls, config.chatSelect)
		}
	}
	return settings
}

func (settings chatSettings) event(kind, text string) ChatEvent {
	return ChatEvent{Kind: kind, Text: text, ModelName: settings.model.currentName(),
		ModelValue: settings.model.Current, Models: settings.model.Choices, Controls: settings.controls}
}

func setChatOption(ctx context.Context, connection *acpConnection, encoder *json.Encoder,
	settings *chatSettings, sessionID string, command chatCommand) error {
	selection, value := settings.model, command.Model
	if command.Control != "" {
		index := slices.IndexFunc(settings.controls, func(control chatSelect) bool { return control.ID == command.Control })
		if index < 0 {
			return encoder.Encode(settings.event("modelResult", "Esta opção não está disponível nesta sessão."))
		}
		selection, value = settings.controls[index], command.Value
	}
	if !slices.ContainsFunc(selection.Choices, func(candidate modelChoice) bool { return candidate.Value == value }) {
		message := "Esta opção não está disponível nesta sessão."
		if command.Control == "" {
			message = "Este modelo não está disponível nesta sessão."
		}
		return encoder.Encode(settings.event("modelResult", message))
	}

	request, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	var response struct {
		ConfigOptions []json.RawMessage `json:"configOptions"`
	}
	params := map[string]string{"sessionId": sessionID, "configId": selection.ID, "value": value}
	if err := connection.call(request, "session/set_config_option", params, &response, nil); err != nil {
		var failure *rpcError
		if errors.As(err, &failure) {
			return encoder.Encode(settings.event("modelResult", failure.Error()))
		}
		return fmt.Errorf("alterar opção da sessão: %w", err)
	}
	settings.update(response.ConfigOptions)
	return encoder.Encode(settings.event("modelResult", ""))
}
