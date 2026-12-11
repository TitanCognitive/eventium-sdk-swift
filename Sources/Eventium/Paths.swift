// Every gateway path this SDK calls, named once.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// ContractTests.testEveryPathIsPublished asserts each one is in the pinned
// document, so a typo or an operation that was never published cannot reach
// a release. ContractTests.testPathTableMatchesPythonSDK asserts this table
// has not diverged from the Python SDK's.
//
// There is deliberately NO /projects entry: the published contract has no
// projects collection. Addressable workspace, project and channel contexts
// come back from /api/me/scopes.

import Foundation

public enum APIPaths {
    public static let all: [String: String] = [
        "health": "/api/health",
        "health_deps": "/api/health/deps",
        "public_config": "/api/public-config",
        "auth_session": "/api/auth/session",
        "auth_logout": "/api/auth/logout",
        "me_scopes": "/api/me/scopes",
        "me_capabilities": "/api/me/capabilities",
        "api_keys": "/api/api-keys",
        "api_key_item": "/api/api-keys/{key_id}",
        "chat_threads": "/api/chat/threads",
        "chat_stream": "/api/chat/stream",
        "webhook_events": "/api/webhooks/events",
        "webhook_endpoints": "/api/webhooks/endpoints",
        "webhook_endpoint_item": "/api/webhooks/endpoints/{endpoint_id}",
        "webhook_deliveries": "/api/webhooks/deliveries",
        "webhook_test": "/api/webhooks/test",
        "mcp_tools": "/api/mcp/tools",
        "mcp_tools_install": "/api/mcp/tools/install",
        "mcp_tools_invoke": "/api/mcp/tools/invoke",
        "skills": "/api/skills",
        "skills_install": "/api/skills/install",
        "marketplace_listings": "/api/marketplace/listings",
        "marketplace_install": "/api/marketplace/listings/{listing_id}/install",
        "documents_ingest": "/api/documents/ingest",
        "media_uploads_init": "/api/media/uploads/init",
        "workspace_agent_selection": "/api/workspaces/{workspace_id}/agent-selection",
        "workspace_memory_selection": "/api/workspaces/{workspace_id}/memory-selection",
        "dev_agent_models": "/api/dev/agent/models",
        "dev_agent_turn": "/api/dev/agent/turn",
        "developer_mcp_test_catalog": "/api/developer/mcp-test/catalog",
    ]

    /// The path registered under `name`.
    ///
    /// Every call site is a literal in this package, so a miss is a
    /// programming error here and not something a caller can cause.
    static func of(_ name: String) -> String {
        guard let path = all[name] else {
            preconditionFailure("Unknown path name: \(name)")
        }
        return path
    }

    /// Substitutes one `{placeholder}`, percent-encoding the value.
    static func fill(_ template: String, _ placeholder: String, _ value: String) -> String {
        template.replacingOccurrences(of: "{\(placeholder)}", with: percentEncode(value))
    }

    /// Percent-encodes a path segment.
    ///
    /// Everything outside RFC 3986's unreserved set is encoded, `/`
    /// included: an identifier containing a slash must not be able to add a
    /// path segment, which is how a crafted id reaches an endpoint the
    /// caller never addressed. Foundation's
    /// `addingPercentEncoding(withAllowedCharacters:)` is close, but its
    /// built-in sets all permit characters this must not, so the set is
    /// written out.
    static func percentEncode(_ value: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
