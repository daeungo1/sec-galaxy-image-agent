// Lab only. Two small Logic Apps for testing without Slack, alerts or image traffic:
//   la-img-slack-mock      answers like the Slack Web API and keeps what the Notifier sent in its run history
//   la-img-ticket-harness  forwards a request to the Ticket workflow (which only Logic Apps may call)
// Never deploy to production. See tests/lab-harness/README.md.
param location string = resourceGroup().location
@description('Ticket workflow under test.')
param ticketName string = 'la-img-ticket-opt1'

var tags = { workload: 'galaxy-image', purpose: 'lab-test' }

resource ticket 'Microsoft.Logic/workflows@2019-05-01' existing = {
  name: ticketName
}

resource mock 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-slack-mock'
  location: location
  tags: tags
  properties: {
    state: 'Enabled'
    definition: loadJsonContent('mock.json')
  }
}

resource harness 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-img-ticket-harness'
  location: location
  tags: tags
  properties: {
    state: 'Enabled'
    definition: json(replace(loadTextContent('harness.json'), '__TICKET_WORKFLOW_ID__', ticket.id))
  }
}

output mockName string = mock.name
output harnessName string = harness.name
