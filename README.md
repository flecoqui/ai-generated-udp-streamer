# AI Generated UDP Tool
## Introduction

This repository contains the source code of several flavors of the same UDP Tool (Streamer, Receiver and Router) written in different languages (GO, RUST, C, DOTNET, JAVA, PYTHON). 

![send-route-recv](./diagrams/send-route-recv.png)

The objective after a serie of tests was to select the UDP Tool with the lower memory footprint and the best performances.


![flavors](./diagrams/flavors.png)


The UDP Tools will be tested either :
- as an application running in the dev container shell in the local machine 
- as a docker container running in the local machine 
- as a kubernetes container running in Azure Kubernetes Cluster

The source code of each flavor of the UDP streamer is generated with the support of AI and Github spec-kit.

## Getting Started

In this repository, you'll find source code, scripts and bicep files to build, deploy and test the AI Generated UDP Tool.

This chapter describes how to :

1. Install the pre-requisites including Visual Studio Code, Dev Container
2. Install Specify Client
3. Initialize the project (not required)


This repository contains the following resources :

- A Dev container under '.devcontainer' folder
- The scripts, bicep files and dataset files used to deploy the infrastructure under: ./scripts/deploy

### Installing the pre-requisites

In order to test the solution, you need first an Azure Subscription, you can get further information about Azure Subscription [here](https://azure.microsoft.com/en-us/free).

You also need to install Git client and Visual Studio Code on your machine, below the links.

|[![Windows](./diagrams/windows_logo.png)](https://git-scm.com/download/win) |[![Linux](./diagrams/linux_logo.png)](https://git-scm.com/download/linux)|[![MacOS](./diagrams/macos_logo.png)](https://git-scm.com/download/mac)|
|:---|:---|:---|
| [Git Client for Windows](https://git-scm.com/download/win) | [Git client for Linux](https://git-scm.com/download/linux)| [Git Client for MacOs](https://git-scm.com/download/mac) |
[Visual Studio Code for Windows](https://code.visualstudio.com/Download)  | [Visual Studio Code for Linux](https://code.visualstudio.com/Download)  &nbsp;| [Visual Studio Code for MacOS](https://code.visualstudio.com/Download) &nbsp; &nbsp;|

Once the Git client is installed you can clone the repository on your machine running the following commands:

1. Create a Git directory on your machine

    ```bash
        c:\> mkdir git
        c:\> cd git
        c:\git>
    ```

2. Clone the repository.
    For instance:

    ```bash
        c:\git> git clone  https://github.com/flecoqui_microsoft/ai-generated-udp-streamer.git
        c:\git> cd ./ai-generated-udp-streamer
        c:\git\ai-generated-udp-streamer>
    ```

### Using Dev Container

#### Installing Dev Container pre-requisites

You need to install the following pre-requisite on your machine

1. Install and configure [Docker](https://www.docker.com/get-started) for your operating system.

   - Windows / macOS:

     1. Install [Docker Desktop](https://www.docker.com/products/docker-desktop) for Windows/Mac.

     2. Right-click on the Docker task bar item, select Settings / Preferences and update Resources > File Sharing with any locations your source code is kept. See [tips and tricks](https://code.visualstudio.com/docs/remote/troubleshooting#_container-tips) for troubleshooting.

     3. If you are using WSL 2 on Windows, to enable the [Windows WSL 2 back-end](https://docs.docker.com/docker-for-windows/wsl/): Right-click on the Docker taskbar item and select Settings. Check Use the WSL 2 based engine and verify your distribution is enabled under Resources > WSL Integration.

   - Linux:

     1. Follow the official install [instructions for Docker CE/EE for your distribution](https://docs.docker.com/get-docker/). If you are using Docker Compose, follow the [Docker Compose directions](https://docs.docker.com/compose/install/) as well.

     2. Add your user to the docker group by using a terminal to run: 'sudo usermod -aG docker $USER'

     3. Sign out and back in again so your changes take effect.

2. Ensure [Visual Studio Code](https://code.visualstudio.com/) is already installed.

3. Install the [Remote Development extension pack](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.vscode-remote-extensionpack)

#### Using Visual Studio Code and Dev Container

1. Launch Visual Studio Code in the folder where you cloned the 'ps-data-foundation-imv' repository

    ```bash
        c:\git\ai-generated-udp-streamer> code .
    ```

2. Once Visual Studio Code is launched, you should see the following dialog box:

    ![Visual Studio Code](./diagrams/reopen-in-container.png)

3. Click on the button 'Reopen in Container'
4. Visual Studio Code opens the Dev Container. If it's the first time you open the project in container mode, it first builds the container, it can take several minutes to build the new container.
5. Once the container is loaded, you can open a new terminal (Terminal -> New Terminal).
6. And from the terminal, you have access to the tools installed in the Dev Container like az client,....

    ```bash
        vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ az login
    ```

#### Installing Specify Client in Dev Container

As the Dev Container is now running, you can install specify-cli in your Dev Container from https://github.com/github/spec-kit.git running the command line below:


    ```bash
        vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ uv tool install specify-cli --from git+https://github.com/github/spec-kit.git
    ```

#### Initializing the Specify Project in Dev Container

As the Specify client is now installed, you can create a new project using the command line below:

    ```bash
        vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ specify init --here
    ```
After this step, the subfolder .github, .specify and .vscode will be created under the root folder.


**Note:** This step is not required if you want to reuse the existing folders .github, .specify and .vscode in the origin repository. You can run this command if you want to start a new project following the subsequent steps in the documentation.  


## How to use Github spec-kit to create and manage the project

Using the dev container in VSCode, as the github spec-kit is already installed, you can run the following commands to create the project. As this repository already contains the AI generated source code, you don't need to run the spec-kit commands below to recreate the project.  

For your information, we left in this chapter all the spec-kit commands used to create the project.  

### Select your AI Model

In Visual Studio Code, select the submenu 'Chat' in menu 'View' to display the Chat window.

Then you can select the Agent which will be associated for your requests. 

    ![Visual Studio Code Agent](./diagrams/gpt-5-codex.png)

For the current project, the AI Model 'GPT-5-Codex (Preview)' has been selected.

Now, the AI model is selected, you can start to build your project:

- Establish project principles
- Create the specifications
- Create a technical implementation plan
- Break down User Stories into Tasks
- Execute Tasks implementation

### Establish project principles

```bash
    /speckit.constitution Fill the constitution with the bare minimum requirements for a command line application running on Linux in the Visual Studio Code Dev Container terminal, in a docker container running in Docker and/or in Kubernetes. Moreover, as the main objective of this project is to compare the performances of the same application written in C, Go, Rust, C#, Python and Java, it's key to generate and consume metrics while running those applications. 
```

### Create the specifications

```bash
    /speckit.specify  The main objective of this project is to compare the performances of the same application written in C, Go, Rust, C#, Python and Java. The application (udptool) is a command line application running on linux. The application support 3 scenarios:
    - stream over UDP a local file toward an IP address and a UDP Port (IP address can be a multicast address)
    - capture a stream associated with an IP address and a UDP port and store the captured data into a local file (IP address can be a multicast address).
    - route a UDP stream from an IP address and an UDP port towards another IP address and an UDP port (IP address can be a multicast address).
    Below the syntax:
    Stream a file over UDP 
    udptool --send  --file $filepath --address $IPAddress:$UDPPort [--counter $counter] [--durationms $durationms] [--bitrate $bitrate]
    Receive a file over UDP 
    udptool --recv  --file $filepath --address $IPAddress:$UDPPort [--counter $counter] [--durationms $durationms]
    Route over UDP 
    udptool --route  --input-address $inIPAddress:$inUDPPort --output-address $outIPAddress:$outUDPPort  [--durationms $durationms]
    
    $filepath is the path to the file which will be streamed or captured
    $IPAddress is the IP Address associated with Stream or Capture scenario, it could be a multicast address.
    $UDPPort is the UDP port associated with Stream or Capture scenario.
    $counter is the number of times you want to stream or capture the file. If $counter value is 0, the application will permanently stream the file or capture the stream.
    $durationms is the maximum duration in ms of the process, when the current duration of the process is over this value, the application will exit. if $durationms value is 0, there is no duration limit. By default $durationms=0.$inIPAddress is the input IP Address associated with Route scenario, it could be a multicast address.
    $bitrate is the transmission bitrate in bits per second
    $inUDPPort is the input UDP port associated with Route scenario.
    $outIPAddress is the output IP Address associated with Route scenario, it could be a multicast address.
    $outUDPPort is the output UDP port associated with Route scenario.
    
    For the stream scenario, each file will be streamed in the following sequences:    
    'FILE:[name of filen]\n'
    'LENGTH:[size of the file in byte]\n'
    [content of the file]

    For the capture scenario, the application will wait for the characters 'FILE:' to trigger the capture file process.

    The expected deliverables are:
    - udptoolc binary generated with C source code
    - udptoolgo binary generated with Go source code
    - udptoolrust binary generated with Rust source code
    - udptoolpython binary generated with Python source code
    - udptooljava binary generated with Java source code
    - udptooldotnet binary generated with C# source code

    Ideally, all the binaries must be self contained (one single binary file for each application).

    For each application a dockerfile is delivered to run the application in docker or kubernetes.

    Each application will be tested with a bash script to test the application with all the scenarios (stream, capture, route) with unicast and multicast IP address in the dev container.
    Each application will be tested with a bash script to test the application with all the scenarios (stream, capture, route) with unicast and multicast IP address in docker.
    Each application will be tested with a bash script to test the application with all the scenarios (stream, capture, route) with unicast and multicast IP address in kuberenetes cluster.
    
    A script to deploy the infrastructure (kubernetes cluster in Azure) will also be delivered.
    Could you update the script scripts/deploy/deploy-aks.sh to deploy in Azure an AKS Cluster and an Azure Container Registry linked with the AKS Cluster.
    You could use a bicep file to define the infrastructure to deploy (AKS+ACR).
    Moreover, the AKS Cluster will support natively Prometheus and Grafana. The Grafana dashboard will allow the user to monitor the containers running in the Cluster.

    After each test, the following performance metrics will be shared:
    stream scenario memory peak usage
    stream scenario memory average usage
    stream scenario storage size on disk for the application

    time to stream and capture one single file of 1MB
    average bitrate to stream and capture one single file of 1MB
    peak bitrate to stream and capture one single file of 1MB
    
    time to stream and capture 100 files of 10KB
    average bitrate to stream and capture 100 files of 10KB
    peak bitrate to stream and capture 100 files of 10KB
    
    time to stream and capture 100 files of 1MB
    average bitrate to stream and capture 100 files of 1MB
    peak bitrate to stream and capture 100 files of 1MB

    time to stream, route and capture one single file of 1MB
    average bitrate to stream, route and capture one single file of 1MB
    peak bitrate to stream, route and capture one single file of 1MB

    time to stream, route and capture 100 files of 10KB
    average bitrate to stream, route and capture 100 files of 10KB
    peak bitrate to stream, route and capture 100 files of 10KB

    time to stream, route and capture 100 files of 1MB
    average bitrate to stream, route and capture 100 files of 1MB
    peak bitrate to stream, route and capture 100 files of 1MB
    

```
### Create a technical implementation plan

```bash
    /speckit.plan     Could you create a user story to implement udptoolc?
    Could you create a user story to implement udptoolgo?
    Could you create a user story to implement udptoolrust?
    Could you create a user story to implement udptoolpython?
    Could you create a user story to implement udptooljava?
    Could you create a user story to implement udptooldotnet?
    Could you create a user story to prepare the bash script to test all the binaries above running in the dev container terminal?  
    Could you create a user story to prepare the bash script to test all the binaries above running in containers in docker?  
    Could you create a user story to prepare the bash script to test all the binaries above running in containers in kubernetes?  
    Could you create a user story to generate the metrics when testing all the binaries above running in the dev container terminal?  
    Could you create a user story to generate the metrics when testing all the binaries above running in containers in docker?  
    Could you create a user story to generate the metrics when testing all the binaries above running in containers in kubernetes?  

```

### Break down into tasks

```bash
    /speckit.task  break this into tasks
```
After this step, the list of user stories is displayed.

### Execute implementation

```bash
    /specific.implement the tasks for the user story 1
    /specific.implement the tasks for the user story 2
    /specific.implement the tasks for the user story 3
    /specific.implement the tasks for the user story 4
    /specific.implement the tasks for the user story 5
```


## Using udptool

The previous chapter describes how AI Model was used to create the project and wrote the different flavors of the udptool.
In the current chapter describes how to use and test udptool in different environments. 

### Preparing the environment to run udptool

The udptool flavors can be tested on your local machine running Visual Studio Code in the dev container terminal. As soon as the Dev Container is running on your machine, you are ready to test UDP Tool on your machine.

![devcontainer-infra](./diagrams/infra-devcontainer.png)

The udptool flavors can also be tested on your local machine running in docker containers. As soon as the Dev Container is running on your machine, you are ready to test UDP Tool on your machine.

![docker-infra](./diagrams/infra-docker.png)

Finally, you can also test the udptool flavors in Azure in Azure Kubernetes Cluster. With the Azure infrastructure you can use Grafana Dashboard to display the performances associated with each flavor. In order to test UDP Tool on Azure, you need first to deploy the infrastructure.

![kubernetes-infra](./diagrams/infra-aks.png)

#### Deploying Azure Kubernetes Service, Azure Container Registry and Grafana Dashboard

This paragraph describe how to deploy Azure Kubernetes Service, Azure Container Registry and Grafana Dashboard. 
The script [deploy-aks.sh](./scripts/deploy/deploy-aks.sh) will  be used to deploy the infrastructure.

You can use the following option to define the parameters of your dpeloyment:

| Option | Description | Default |
|--------|-------------|---------|
| `--resource-group <name>` | Azure resource group name | `rg-udptool-benchmark` |
| `--cluster <name>` | AKS cluster name | `aks-udptool` |
| `--acr <name>` | ACR name (must be globally unique) | `acrudptool<random>` |
| `--location <region>` | Azure region | `eastus` |
| `--node-count <n>` | Number of AKS nodes | `3` |
| `--node-vm-size <size>` | VM size for nodes | `Standard_D4s_v3` |
| `--namespace <name>` | Kubernetes namespace | `udptool-benchmark` |
| `--skip-cluster` | Skip AKS creation (only setup namespace) | `false` |
| `--skip-build` | Skip building/pushing Docker images | `false` |
| `--dry-run` | Preview without deploying | `false` |
| `--help` | Show help message | - |

You can also use the following environment variables:
You can also set these via environment variables:

| Option | Description |
|--------|-------------|
| `RESOURCE_GROUP` | Azure resource group name |
| `CLUSTER_NAME` | AKS cluster name |
| `ACR_NAME` | ACR name (must be globally unique) |
| `LOCATION` | Azure region |
| `NODE_COUNT` | Number of AKS nodes |
| `NODE_VM_SIZE` | VM size for nodes |

You'll find detailed information about the deployment in this document [README.md](./scripts/deploy/README.md).

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ export RESOURCE_GROUP="my-rg"
export LOCATION="westus2"
export CLUSTER_NAME="my-aks"
export ACR_NAME="myacr12345"
export NODE_COUNT="5"
export NODE_VM_SIZE="Standard_D8s_v3"

./scripts/deploy/deploy-aks.sh
```

At least, the deployment configuration will be stored in the file:
- `artifacts/aks-config.env` - Environment variables for scripts

Example `aks-config.env`:
```bash
RESOURCE_GROUP=rg-udptool-benchmark
LOCATION=eastus
CLUSTER_NAME=aks-udptool
ACR_NAME=acrudptool12345678
ACR_LOGIN_SERVER=acrudptool12345678.azurecr.io
GRAFANA_ENDPOINT=https://grafana-aks-udptool-xyz.wus2.grafana.azure.com
GRAFANA_NAME=grafana-aks-udptool
NAMESPACE=udptool-benchmark
```

#### Undeploying Azure Kubernetes Service, Azure Container Registry and Grafana Dashboard

You'll find detailed information about how to cleanup the infrastructure in this document [README.md](./scripts/deploy/README.md).

You can run the command below to remove the resource group associated with Azure Kubernetes Service and Azure Container Registry

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/deploy/destroy-aks.sh --resource-group <resource-group>
```

### Building UDP Tool

This chapter describes how to build the UDP Tool binaries and run end-to-end tests in different environments.

Currently, 6 flavors of the UDP Tool are supported c, rust, go, dotnet, java and python.

![Flavor](./diagrams/flavors.png)


#### Building application running in Dev Container

All UDP Tool implementations can be built directly in the Dev Container terminal. The following commands will build all language implementations:

##### Building all the binairies

Using the script scripts/build/build.sh, you can build all the flavor of udptool binaries (c, go, rust, dotnet, java, python) 

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ scripts/build/build.sh
```


##### Building C implementation

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd src/c/udptoolc
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/c/udptoolc (main) $ make clean
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/c/udptoolc (main) $ make
```

The binary will be available at `bin/udptoolc`.

##### Building Go implementation

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd src/go/udptoolgo
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/go/udptoolgo (main) $ go build -o ../../../bin/udptoolgo .
```

The binary will be available at `bin/udptoolgo`.

##### Building Rust implementation

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd src/rust/udptoolrust
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/rust/udptoolrust (main) $ cargo build --release
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/rust/udptoolrust (main) $ cp target/release/udptoolrust ../../../bin/
```

The binary will be available at `bin/udptoolrust`.

##### Building .NET implementation

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd src/dotnet/udptooldotnet
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/dotnet/udptooldotnet (main) $ dotnet publish -c Release -o ../../../bin/udptooldotnet
```

The binary will be available at `bin/udptooldotnet/udptooldotnet`.

##### Building Python implementation

The Python implementation doesn't require compilation. It can be run directly using the Python interpreter:

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ python3 src/python/udptoolpython/main.py --help
```

##### Building Java implementation

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd src/java/udptooljava
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/java/udptooljava (main) $ javac -d bin src/com/udptool/Main.java
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/java/udptooljava/bin (main) $ cd bin
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/java/udptooljava/bin (main) $ jar cfe udptooljava.jar com.udptool.Main com/udptool/*.class
    vscode ➜ /workspaces/ai-generated-udp-streamer/src/java/udptooljava/bin (main) $ cp udptooljava.jar ../../../../bin/
```

The binary will be available at `bin/udptooljava.jar`.

#### Building Docker images

All UDP Tool implementations can be containerized using Docker. Use the provided script to build all Docker images:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/build/build-docker.sh
```

This command will:
- Build Docker images for all 6 language implementations (C, Go, Rust, .NET, Python, Java)
- Tag images as `udptool-{language}:benchmark` and `udptool-{language}:latest`
- Run basic benchmarks to verify the builds

To build a specific language implementation:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/build/build-docker.sh --language c --artifacts artifacts/docker-build
```

Supported language values: `c`, `go`, `rust`, `dotnet`, `python`, `java`


#### Building Kubernetes images

All UDP Tool implementations can be containerized and run in Azure Kubernetes ClusterDocker. Use the provided script to build all Docker images which will be used in AKS:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/build/build-aks.sh
```

Before running this command, you need to first have dployed the Azure Kubernetes Service and the Azure Container Registry where the kubernetes images will be stored. The script ./scripts/build/build-aks.sh will use the configuration file `artifacts/aks-config.env` to retrieve the ACR name from.

This command will:
- Build Docker images for all 6 language implementations (C, Go, Rust, .NET, Python, Java)
- Tag images as `udptool-{language}:benchmark` and `udptool-{language}:latest`
- Run basic benchmarks to verify the builds

To build a specific language implementation:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/build/build-aks.sh --language c --artifacts artifacts/docker-build
```

Supported language values: `c`, `go`, `rust`, `dotnet`, `python`, `java`

### Testing UDP Tool

#### Running end-to-end tests in Dev Container

The repository includes comprehensive test suites to validate UDP send/receive and routing functionality.

##### Send-Recv Test

The first test scenario will test sender and receiver.

![send-recv](./diagrams/send-recv.png)

The command line below, validates direct UDP communication between sender and receiver at 1Mbps for all flavors. During this test a 1 MBytes file is exchanged between sender and receiver:

```bash
    vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ cd /workspaces/ai-generated-udp-streamer && LANGUAGES="c go rust dotnet java python" BITRATE_BPS=1000000 scripts/test/test-send-recv.sh
```

**What it tests:**
- Sends a test file via UDP from sender to receiver
- Validates byte-perfect file transmission
- Verifies metrics (bytes sent/received)
- Tests all 6 language implementations (LANGUAGES="c go rust dotnet java python")
- Tests at 1 Mbps (BITRATE_BPS=1000000)

**Expected output:**
```
[INFO] Cleaning up any stray processes on port 19999...
[INFO] UDP Send/Recv Test Suite
[INFO] ========================
[INFO] Bitrate: 1000000 bps (1.0 Mbps)
[INFO] Creating test file...
[INFO] Test file: /workspaces/ai-generated-udp-streamer/artifacts/send-recv-test/test_data.txt (1048576 bytes)
[INFO] Testing languages: c go rust dotnet java python
[INFO] Bitrate: 1 Mbps

[INFO] Testing C...
[INFO]   Starting C receiver...
[INFO]   Starting C sender...
[INFO]   ✓ C passed (1048576 bytes)

[INFO] Testing Go...
[INFO]   Starting Go receiver...
[INFO]   Starting Go sender...
[INFO]   ✓ Go passed (1048576 bytes)

[INFO] Testing Rust...
[INFO]   Starting Rust receiver...
[INFO]   Starting Rust sender...
[INFO]   ✓ Rust passed (1048576 bytes)

[INFO] Testing .NET...
[INFO]   Starting .NET receiver...
[INFO]   Starting .NET sender...
[INFO]   ✓ .NET passed (1048576 bytes)

[INFO] Testing Java...
[INFO]   Starting Java receiver...
[INFO]   Starting Java sender...
[INFO]   ✓ Java passed (1048576 bytes)

[INFO] Testing Python...
[INFO]   Starting Python receiver...
[INFO]   Starting Python sender...
[INFO]   ✓ Python passed (1048576 bytes)

========================================
[INFO] Test Summary
========================================
[INFO] Total tests: 6
[INFO] Passed: 6
[INFO] Failed: 0
========================================
[INFO] All tests passed!
```

##### Send-Route-Recv Test

The second test scenario will test sender, router and receiver.

![send-route-recv](./diagrams/send-route-recv.png)

This test validates UDP routing through a 3-process architecture (sender → router → receiver):

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-send-route-recv.sh
```

**What it tests:**
- Sender transmits file to router
- Router forwards packets to receiver
- Receiver captures and stores the file
- Validates byte-perfect transmission through the routing chain
- Verifies router metrics (bytes forwarded, packet count)
- Tests all 6 language implementations

**Expected output:**
```
[INFO] UDP Send-Route-Recv Test Suite
[INFO] ==============================
[INFO] Test file: .../test_route_data.txt (1266 bytes)
[INFO] Testing C...
[INFO]   ✓ C passed (1266 bytes, router forwarded 1303 bytes in 3 packets)
[INFO] Testing Go...
[INFO]   ✓ Go passed (1266 bytes, router forwarded 1303 bytes in 3 packets)
...
[INFO] All tests passed!
```

#### Running end-to-end tests in Docker

The repository includes Docker-specific test suites that run each process in isolated containers with separate volumes.

##### Docker Send-Recv Test

This test runs sender and receiver in separate Docker containers:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-recv.sh
```

**Architecture:**
- **Sender container:** Mounts volume with input file (read-only)
- **Receiver container:** Mounts volume for output file (read-write)
- **Network:** Uses host networking for direct UDP communication

**What it tests:**
- Each language implementation runs in its own containerized environment
- File is copied to sender's volume
- Received file is read from receiver's volume
- Validates byte-perfect transmission
- Tests all 6 language implementations

**Expected output:**
```
[INFO] Docker UDP Send/Recv Test Suite
[INFO] ================================
[INFO] Test file: .../test_data.txt (768 bytes)
[INFO] Testing C...
[INFO]   Starting C receiver container...
[INFO]   Starting C sender container...
[INFO]   ✓ C passed (768 bytes)
...
[INFO] All tests passed!
```

##### Docker Send-Route-Recv Test

This test runs sender, router, and receiver in three separate Docker containers:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-route-recv.sh
```

**Architecture:**
- **Sender container:** Mounts volume with input file (read-only)
- **Router container:** Runs without file I/O, forwards UDP packets
- **Receiver container:** Mounts volume for output file (read-write)
- **Network:** Uses host networking for UDP communication

**What it tests:**
- 3-container architecture validates end-to-end routing
- Each container operates with isolated volumes
- Router forwards packets between sender and receiver
- Validates byte-perfect transmission through Docker network
- Verifies router metrics (bytes forwarded, packet count)
- Tests all 6 language implementations

**Expected output:**
```
[INFO] Docker UDP Send-Route-Recv Test Suite
[INFO] ======================================
[INFO] Test file: .../test_route_data.txt (1340 bytes)
[INFO] Testing C...
[INFO]   Starting C router container...
[INFO]   Starting C receiver container...
[INFO]   Starting C sender container...
[INFO]   ✓ C passed (1340 bytes, router forwarded 1367 bytes in 3 packets)
...
[INFO] All tests passed!
```

**Note:** The router forwards more bytes than the file size because it includes protocol headers (FILE: and LENGTH: headers plus the actual file content).

### Test results location

All test artifacts are stored in the `artifacts` directory:
- Dev container tests: `artifacts/send-recv-test/` and `artifacts/send-route-recv-test/`
- Docker tests: `artifacts/docker-send-recv-test/` and `artifacts/docker-send-route-recv-test/`

Each test directory contains:
- Input and output files for each language
- JSON logs with metrics (bytes sent/received/forwarded, elapsed time)
- Router metrics (for routing tests)

### Performance Testing

The repository includes comprehensive performance test suites that measure memory consumption, CPU usage, and bitrate for each language implementation.

#### Dev Container Performance Tests

**Send-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-send-recv-perf.sh
```

**What it measures:**
- **Memory consumption:** Min, max, and average RSS (Resident Set Size) in KB for sender and receiver
- **CPU usage:** Min, max, and average CPU percentage for sender and receiver
- **Bitrate:** Bits per second transmission rate
- **Execution time:** Elapsed time in milliseconds

**Send-Route-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-send-route-recv-perf.sh
```

**What it measures:**
- **Memory consumption:** Per-process metrics (sender, router, receiver) in KB
- **CPU usage:** Per-process CPU percentage
- **Packets forwarded:** Number of UDP packets routed
- **Bitrate:** End-to-end transmission rate

**Performance monitoring:**
- Samples process metrics every 100ms using `ps`
- Tracks RSS memory, virtual memory, and CPU percentage
- Generates CSV files with time-series data
- Produces JSON performance reports per language

**Example output:**
```
[INFO] Testing C...
[INFO]   ✓ C passed (102400 bytes)
[PERF]    Sender: 2048.50 KB RAM (peak: 2304.00 KB), 15.30% CPU (peak: 45.20%), 65536000.00 bps
[PERF]    Receiver: 2012.30 KB RAM (peak: 2200.00 KB), 12.50% CPU (peak: 38.10%)
```

**Performance reports:**
Each test generates:
- Individual performance JSON for each language (`{lang}_perf.json`)
- CSV monitoring data with time-series metrics (`{lang}_{sender|receiver|router}_monitor.csv`)
- Summary performance report (`performance_summary.json`) aggregating all results

#### Docker Performance Tests

**Docker Send-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-recv-perf.sh
```

**Docker Send-Route-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-route-recv-perf.sh
```

**What it measures:**
- **Container memory:** Memory usage in MB using `docker stats`
- **Container CPU:** CPU percentage from Docker runtime
- **Bitrate:** Transmission rate between containers
- **Resource limits:** Memory limits and usage percentages

**Monitoring approach:**
- Uses `docker stats` to collect container metrics
- Polls every 200ms for real-time resource tracking
- Measures actual container overhead vs native execution
- Produces comparative metrics for containerized vs bare-metal performance

**Example output:**
```
[INFO] Testing Go...
[INFO]   ✓ Go passed (102400 bytes)
[PERF]    Sender: 12.50 MB RAM (peak: 15.20 MB), 8.30% CPU (peak: 25.40%), 65536000.00 bps
[PERF]    Receiver: 11.80 MB RAM (peak: 14.50 MB), 7.10% CPU (peak: 22.30%)
```

**Docker monitoring advantages:**
- Includes container overhead in measurements
- Reflects real-world deployment scenarios
- Compares image efficiency across languages
- Validates resource limits and constraints

#### AKS Performance Tests

**AKS Send-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-aks-send-recv-perf.sh
```

**AKS Send-Route-Recv Performance Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-aks-send-route-recv-perf.sh
```


### Load Testing 

Load test scenarios:
- **Small file burst test:** Transmit 1 KB file repeatedly for 1 minute
  - Measures throughput under high packet count
  - Tests protocol overhead efficiency
  
- **Large file sustained test:** Transmit 4 MB file repeatedly for 1 minute
  - Measures sustained bandwidth capacity
  - Tests memory stability under load
  - Validates data integrity over extended periods

**Implementation approach:**
- Use `--durationms 60000` parameter for 1-minute tests
- Use `--counter 0` for continuous transmission
- Monitor resource trends over time
- Generate throughput graphs from CSV data

#### Dev Container Load Tests

**Dev Container Send-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-send-recv-load.sh
```

**Dev Container Send-Route-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-send-route-recv-load.sh
```

#### Docker Load Tests

**Docker Send-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-recv-load.sh
```

**Docker Send-Route-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-docker-send-route-recv-load.sh
```

#### AKS Load Tests

**AKS Send-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-aks-send-recv-load.sh
```

**AKS Send-Route-Recv Load Test:**

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-aks-send-route-recv-load.sh
```

### Chain Load Testing on AKS

If you already have deployed a Kubernetes Cluster in Azure, you can use the script test-aks-chain-load.sh to compare the performances of the route feature for each flavor. 

![chain](./diagrams/chain.png)

You only need to run this command:

```bash
vscode ➜ /workspaces/ai-generated-udp-streamer (main) $ ./scripts/test/test-aks-chain-load.sh
```

Moreover, as Azure Managed Grafana service is deployed along with azure Kubernetes Service, you can import the Grafana Dashboard [chain-benchmark.json](./grafana/dashboards/chain-benchmark.json) on the Grafana Managed Dashboard.

On the Azure Granafa Dashboard, select the 'Dashboards' folder and click on the 'New' button to select the 'Import' submenu to import the chain-benchmark dashboard. 

![import-dashboard](./diagrams/import-dashboard.png)


After few seconds, the dashboard displays several metrics related to the UDP Tool.

![dashboard](./diagrams/grafana_dashboard.png)

Below, the video of this load testing scenario with the Grafana Dashboard:

https://github.com/user-attachments/assets/937f5b91-6230-4e0c-bbfc-885b1f59cc2e

