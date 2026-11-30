// Azure Container Apps: managed environment (Log Analytics backed) + ACR
// (Basic — the only daily-rated resource, $0.1666/day) + the upload app with
// external ingress. The app image is a placeholder; CI (or 'az containerapp up')
// pushes the real image to the ACR and updates the app.

param location string
param nameSuffix string
param tags object
param workspaceCustomerId string
@secure()
param workspaceSharedKey string // Log Analytics shared key for the ACA environment (never printed)
param storageAccountName string
param imageContainerName string

@description('Image of the upload app. Default = public MCR placeholder (only needs to be pullable; its revision is unhealthy until the real image is pushed). Do not pass a private ACR image here: the app has no registry credentials in this template. containerapp-deploy.yml (triggered after every infra-deploy) puts the real image back.')
param uploadAppImage string = 'mcr.microsoft.com/azuredocs/containerapps-helloworld:latest'

@description('Shared token required in the X-Upload-Token header of /upload (stored as an ACA secret, never in code). Pass your own value so it survives redeploys; otherwise a random GUID per deployment. Read back with: az containerapp secret show --secret-name upload-token.')
@secure()
param uploadToken string = newGuid()

var environmentName = 'cae-${nameSuffix}'
var acrName = 'acr${nameSuffix}'
var appName = 'ca-upload-${nameSuffix}'

// the app has no managed identity (Express environments reject it), so blob
// uploads authenticate with the storage connection string (kept as an ACA secret)
resource storageAccount 'Microsoft.Storage/storageAccounts@2025-06-01' existing = {
  name: storageAccountName
}

resource acr 'Microsoft.ContainerRegistry/registries@2025-11-01' = {
  name: acrName
  location: location
  tags: tags
  sku: {
    name: 'Basic' // cheapest tier ($0.1666/day, 10 GB included)
  }
  properties: {
    publicNetworkAccess: 'Enabled'
    adminUserEnabled: true // Express environments reject registry auth via managed identity (ExpressRegistrySystemIdentityNotSupported) -> admin credentials
  }
}

resource environment 'Microsoft.App/managedEnvironments@2025-07-01' = {
  name: environmentName
  location: location
  tags: tags
  // NOTE: no environment-level `identity` on purpose. Express environments
  // (e.g. Azure for Students) reject it with
  // ExpressEnvironmentManagedIdentityNotSupported. Registry credentials are set by
  // containerapp-deploy.yml (see the registry note on the app below).
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: workspaceCustomerId
        sharedKey: workspaceSharedKey
      }
    }
    // NOTE: if creation fails with AKSCapacityHeavyUsage, switch 'location' in
    // main.bicep to the next region recommended by scripts/preflight.sh.
  }
}

resource app 'Microsoft.App/containerApps@2025-07-01' = {
  name: appName
  location: location
  tags: tags
  // NOTE: no app-level `identity` either. Express environments reject it with
  // ExpressSystemAssignedIdentityNotSupported -> Storage via connection string.
  properties: {
    environmentId: environment.id
    configuration: {
      ingress: {
        external: true
        targetPort: 8080
        transport: 'auto'
      }
      secrets: [
        {
          name: 'upload-token'
          value: uploadToken
        }
        {
          name: 'storage-connection-string'
          value: 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${az.environment().suffixes.storage}'
        }
      ]
      // NOTE: no `registries` entry here on purpose. This template only ever deploys
      // the public MCR placeholder image. Express environments (e.g. Azure for
      // Students) reject managed-identity registry auth
      // (ExpressRegistrySystemIdentityNotSupported) and did not accept the ACR admin
      // credentials declared in the ARM request ("Authentication failed when pulling
      // container image ... Provide 'registryCredentials'"). containerapp-deploy.yml
      // therefore sets the ACR admin user via `az containerapp registry set
      // --username/--password` and then switches the app to the ACR image.
    }
    template: {
      containers: [
        {
          name: 'upload-app'
          // placeholder: any pullable image; replaced by the real app via containerapp-deploy
          // by the real image via containerapp-deploy.yml / the uploadAppImage param
          image: uploadAppImage
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
          env: [
            {
              name: 'STORAGE_ACCOUNT_NAME'
              value: storageAccountName
            }
            {
              name: 'CONTAINER_NAME'
              value: imageContainerName
            }
            {
              name: 'PORT'
              value: '8080'
            }
            {
              name: 'UPLOAD_TOKEN'
              secretRef: 'upload-token'
            }
            {
              name: 'STORAGE_CONNECTION_STRING'
              secretRef: 'storage-connection-string'
            }
          ]
        }
      ]
      scale: {
        minReplicas: 0 // scale to zero -> $0 while idle (cost guardrail)
        maxReplicas: 3
      }
    }
  }
}

output name string = app.name
output fqdn string = app.properties.configuration.ingress.fqdn
output acrId string = acr.id
output acrName string = acr.name
output acrLoginServer string = acr.properties.loginServer
