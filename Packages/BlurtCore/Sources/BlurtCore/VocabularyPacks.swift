import CryptoKit
import Foundation

public struct VocabularyPack: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let terms: [String]
    public let sourceURLs: [String]

    public init(id: String, title: String, detail: String, terms: [String], sourceURLs: [String]) {
        self.id = id
        self.title = title
        self.detail = detail
        self.terms = terms
        self.sourceURLs = sourceURLs
    }

    public func portableFile() throws -> VocabularyPackFile {
        let identifiers = [
            "kubernetes": "a0a68482-fb58-4aac-8598-b6b48a6a4fde",
            "azure": "be4c2b83-bc40-4ef4-80cb-6c069d5a927d",
            "windows-apps": "7599cbd6-d63d-4bd6-9fba-648863f04011"
        ]
        guard let raw = identifiers[id], let identifier = UUID(uuidString: raw) else {
            throw VocabularyPackError.invalid("This starter pack has no stable publishing identity.")
        }
        let document = VocabularyPackFile(
            pack: .init(id: identifier, name: title, description: detail, sourceURLs: sourceURLs),
            entries: terms.map { term in
                let id = SHA256.hash(data: Data(VocabularyStore.canonicalKey(term).utf8))
                    .map { String(format: "%02x", $0) }.joined()
                return VocabularyPackEntry(id: id, term: term)
            }
        )
        try VocabularyPackCodec.validate(document)
        return document
    }

    public static let builtIn: [VocabularyPack] = [
        VocabularyPack(
            id: "kubernetes",
            title: "Kubernetes",
            detail: "Core Kubernetes control-plane, workload, storage, and troubleshooting terms.",
            terms: [
                "Kubernetes", "kubectl", "Pod", "Deployment", "StatefulSet", "DaemonSet",
                "ReplicaSet", "Job", "CronJob", "Namespace", "Service", "Ingress", "Gateway",
                "ConfigMap", "Secret", "PersistentVolume", "PersistentVolumeClaim",
                "StorageClass", "ServiceAccount", "Role", "RoleBinding", "ClusterRole",
                "ClusterRoleBinding", "kubelet", "kube-proxy", "etcd", "CoreDNS", "Helm",
                "CNI", "CSI", "RBAC", "HPA", "PDB", "CrashLoopBackOff", "ImagePullBackOff",
                "OOMKilled", "Kustomize", "containerd", "nodeSelector", "toleration"
            ],
            sourceURLs: [
                "https://kubernetes.io/docs/concepts/",
                "https://kubernetes.io/docs/reference/kubectl/"
            ]
        ),
        VocabularyPack(
            id: "azure",
            title: "Azure",
            detail: "Microsoft Azure platform, service, identity, and operations vocabulary.",
            terms: [
                "Azure", "AKS", "Azure Kubernetes Service", "Azure Monitor",
                "Application Insights", "Log Analytics", "Azure Resource Manager", "Bicep",
                "Azure CLI", "Azure PowerShell", "Azure DevOps", "Azure Pipelines",
                "Azure Repos", "Azure Key Vault", "Azure Storage", "Blob Storage",
                "Azure Functions", "Azure App Service", "Azure Container Registry", "ACR",
                "Azure Virtual Machines", "VMSS", "Virtual Network", "VNet",
                "Azure Load Balancer", "Azure Front Door", "Microsoft Entra ID",
                "Managed Identity", "Azure Policy", "Cosmos DB"
            ],
            sourceURLs: ["https://learn.microsoft.com/azure/"]
        ),
        VocabularyPack(
            id: "windows-apps",
            title: "Windows applications",
            detail: "Common Windows desktop tools and Microsoft productivity applications.",
            terms: [
                "Windows Terminal", "PowerShell", "Command Prompt", "File Explorer",
                "Task Manager", "Event Viewer", "Registry Editor", "Device Manager",
                "Microsoft Defender", "Microsoft Edge", "Microsoft Teams", "Outlook", "Word",
                "Excel", "PowerPoint", "OneNote", "OneDrive", "Visual Studio",
                "Visual Studio Code", "PowerToys", "Sysinternals", "Process Explorer",
                "Process Monitor", "Remote Desktop", "WSL"
            ],
            sourceURLs: [
                "https://learn.microsoft.com/windows/terminal/",
                "https://learn.microsoft.com/windows/powertoys/",
                "https://learn.microsoft.com/sysinternals/"
            ]
        )
    ]
}
