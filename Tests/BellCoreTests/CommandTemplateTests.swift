import BellCore
import Testing

struct CommandTemplateTests {
    @Test func queryRequiresAnEntireTraceIDAndTrimsPastedWhitespace() {
        var template = CommandTemplate()
        template.kind = .query
        template.source = "parent_id is None and trace_id=='{{trace_id}}'"
        template.variables["trace_id", default: .init()].pattern = "[0-9a-fA-F]{32}"
        let traceID = "11111111111111112222222222222222"
        #expect(template.fill([:]) == nil)
        #expect(template.fill(["trace_id": traceID + "f"]) == nil)
        #expect(template.fill(["trace_id": " \(traceID)\n"]) == "parent_id is None and trace_id=='\(traceID)'")
    }

    @Test func terminalVariablesAreQuotedAndRepeatedWithoutTouchingDockerFormat() {
        var template = CommandTemplate()
        template.source = "docker inspect --format '{{.Name}}' {{container}} {{container}} {{other}}"
        template.variables["other", default: .init()].defaultValue = "backup_1"
        #expect(template.variableNames == ["container", "other"])
        let value = "my container's name; x"
        let argument = "'my container'\\''s name; x'"
        #expect(template.fill(["container": value]) == "docker inspect --format '{{.Name}}' \(argument) \(argument) backup_1")
        #expect(template.fill(["container": "a\nb"]) == nil)
    }

    @Test func validationRejectsInvalidRulesAndDefaultsButDropsUnusedFields() {
        var template = CommandTemplate()
        template.name = "  Example  "
        template.source = "echo {{value}}"
        template.variables["value", default: .init()].pattern = "["
        #expect(template.validated == nil)
        template.variables["value"]?.pattern = "[0-9]+"
        template.variables["value"]?.defaultValue = "abc"
        #expect(template.validated == nil)
        template.variables["value"]?.defaultValue = "42"
        template.variables["old", default: .init()].pattern = "["
        let valid = template.validated
        #expect(valid?.name == "Example")
        #expect(valid?.variables["old"] == nil)
        #expect(valid?.fill([:]) == "echo 42")
    }
}
