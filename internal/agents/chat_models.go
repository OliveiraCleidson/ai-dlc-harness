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
	Value       string `json:"value"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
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
	context   *chatContextTracker
}

func (settings *chatSettings) update(options []json.RawMessage) {
	next := readChatSettings(options)
	next.fixedMode = settings.fixedMode
	next.context = settings.context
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
		case "model_config":
			switch config.ID {
			case "fast", "fast-mode":
				config.Category = "speed"
			case "ultracode":
				config.Category = "reasoning_mode"
			default:
				continue
			}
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

func sessionConfigUpdate(message rpcMessage) (string, []json.RawMessage) {
	if message.Method != "session/update" || len(message.ID) != 0 {
		return "", nil
	}
	var event struct {
		SessionID string `json:"sessionId"`
		Update    struct {
			Kind    string            `json:"sessionUpdate"`
			Options []json.RawMessage `json:"configOptions"`
		} `json:"update"`
	}
	if json.Unmarshal(message.Params, &event) != nil || event.Update.Kind != "config_option_update" {
		return "", nil
	}
	return event.SessionID, event.Update.Options
}

func (settings chatSettings) event(kind, text string) ChatEvent {
	return ChatEvent{Kind: kind, Text: text, ModelName: settings.model.currentName(),
		ModelValue: settings.model.Current, Models: settings.model.Choices, Controls: settings.controls}
}

func setChatOption(ctx context.Context, connection *acpConnection, encoder *json.Encoder,
	settings *chatSettings, sessionID string, command chatCommand, notify func(rpcMessage) error) error {
	result := func(text string) error {
		event := settings.event("modelResult", text)
		event.Request = command.OptionRequest
		return encoder.Encode(event)
	}
	selection, value := settings.model, command.Model
	if command.Control != "" {
		index := slices.IndexFunc(settings.controls, func(control chatSelect) bool { return control.ID == command.Control })
		if index < 0 {
			return result("Esta opção não está disponível nesta sessão.")
		}
		selection, value = settings.controls[index], command.Value
	}
	if !slices.ContainsFunc(selection.Choices, func(candidate modelChoice) bool { return candidate.Value == value }) {
		message := "Esta opção não está disponível nesta sessão."
		if command.Control == "" {
			message = "Este modelo não está disponível nesta sessão."
		}
		return result(message)
	}

	request, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	var response struct {
		ConfigOptions []json.RawMessage `json:"configOptions"`
	}
	params := map[string]string{"sessionId": sessionID, "configId": selection.ID, "value": value}
	if err := connection.call(request, "session/set_config_option", params, &response, notify); err != nil {
		var failure *rpcError
		if errors.As(err, &failure) {
			return result(failure.Error())
		}
		if errors.Is(err, context.DeadlineExceeded) && ctx.Err() == nil {
			if err := result("O agente não confirmou a opção a tempo. Confira a escolha após reconectar."); err != nil {
				return err
			}
			return fmt.Errorf("%w durante a alteração da opção", ErrAgentDisconnected)
		}
		return fmt.Errorf("alterar opção da sessão: %w", err)
	}
	oldModel := settings.model.Current
	if response.ConfigOptions != nil {
		settings.update(response.ConfigOptions)
	}
	message := ""
	if command.Control == "" && settings.model.Current != value || command.Control != "" &&
		!slices.ContainsFunc(settings.controls, func(option chatSelect) bool { return option.ID == selection.ID && option.Current == value }) {
		message = "O agente não confirmou o valor solicitado."
	}
	if err := result(message); err != nil {
		return err
	}
	if oldModel != settings.model.Current && settings.context != nil {
		return settings.context.clear(settings.model.Current)
	}
	return nil
}
