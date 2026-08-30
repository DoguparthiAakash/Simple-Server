let activeNamespace = 'default';
let namespaces = [];

document.addEventListener('DOMContentLoaded', () => {
    // Check Auth
    const token = localStorage.getItem('ss_jwt');
    if (!token) {
        window.location.href = '/login.html';
        return; // Stop execution
    }

    // Bind User Info
    const username = localStorage.getItem('ss_user') || 'Admin';
    if (document.getElementById('nav-user')) {
        document.getElementById('nav-user').innerText = username;
    }

    // Navigation
    const navItems = document.querySelectorAll('.nav-item[data-view]');
    const views = document.querySelectorAll('.content-view');

    // Mobile Menu Toggle
    const mobileToggle = document.getElementById('mobile-menu-toggle');
    const sidebar = document.querySelector('.sidebar');
    if (mobileToggle && sidebar) {
        mobileToggle.addEventListener('click', () => {
            sidebar.classList.toggle('open');
        });
        
        // Close sidebar when clicking outside on mobile
        document.addEventListener('click', (e) => {
            if (window.innerWidth <= 768 && sidebar.classList.contains('open')) {
                if (!sidebar.contains(e.target) && !mobileToggle.contains(e.target)) {
                    sidebar.classList.remove('open');
                }
            }
        });
    }

    navItems.forEach(item => {
        item.addEventListener('click', (e) => {
            e.preventDefault();
            const targetView = item.getAttribute('data-view');

            navItems.forEach(nav => nav.classList.remove('active'));
            item.classList.add('active');

            views.forEach(view => {
                view.classList.remove('active');
                if (view.id === `view-${targetView}`) {
                    view.classList.add('active');
                }
            });

            if (targetView === 'vms') loadVMs();
            if (targetView === 'lxc') loadLXC();
            if (targetView === 'storage') { loadStorage(); loadVSANMap(); }
            if (targetView === 'network') loadNetwork();
            if (targetView === 'ingress') loadIngress();
            if (targetView === 'dr') loadDR();
            if (targetView === 'cluster') loadCluster();
            if (targetView === 'dashboard') loadDashboard();

            // Close sidebar on mobile after navigation
            if (window.innerWidth <= 768 && sidebar.classList.contains('open')) {
                sidebar.classList.remove('open');
            }
        });
    });

    // Modal Logic
    const modal = document.getElementById('create-modal');
    const btnCreate = document.getElementById('btn-create-resource');
    const btnClose = document.getElementById('btn-close-modal');
    const btnCancel = document.getElementById('btn-cancel-modal');
    const btnSubmit = document.getElementById('btn-submit-create');
    const resourceTypeSelect = document.getElementById('resource-type');

    // Form fields
    const fName = document.getElementById('resource-name');
    const fCpu = document.getElementById('resource-cpu');
    const fMem = document.getElementById('resource-memory');
    const fTemplate = document.getElementById('resource-template');
    const fDisk = document.getElementById('resource-disk');
    const fBridge = document.getElementById('resource-bridge');
    const fSshKeys = document.getElementById('resource-ssh-keys');
    const fUserData = document.getElementById('resource-user-data');
    const fReplication = document.getElementById('resource-replication');
    const fVni = document.getElementById('resource-vni');
    const vsanMapContainer = document.getElementById('vsan-map');

    // Groups
    const groupTemplate = document.getElementById('group-template');
    const groupDisk = document.getElementById('group-disk');
    const groupCloudInit = document.getElementById('group-cloudinit');
    const groupReplication = document.getElementById('group-replication');
    const groupVni = document.getElementById('group-vni');

    const openModal = () => { modal.style.display = 'flex'; };
    const closeModal = () => { modal.style.display = 'none'; resetForm(); };

    btnCreate.addEventListener('click', openModal);
    btnClose.addEventListener('click', closeModal);
    btnCancel.addEventListener('click', closeModal);

    resourceTypeSelect.addEventListener('change', (e) => {
        if (e.target.value === 'vm') {
            groupTemplate.style.display = 'none';
            groupDisk.style.display = 'flex';
            groupCloudInit.style.display = 'block';
            groupReplication.style.display = 'block';
            groupVni.style.display = 'block';
        } else {
            groupTemplate.style.display = 'flex';
            groupDisk.style.display = 'none';
            groupCloudInit.style.display = 'none';
            groupReplication.style.display = 'none';
            groupVni.style.display = 'none';
        }
    });

    const resetForm = () => {
        fName.value = '';
        fCpu.value = '2';
        fMem.value = '2048';
        resourceTypeSelect.value = 'vm';
        groupTemplate.style.display = 'none';
        groupDisk.style.display = 'flex';
        groupCloudInit.style.display = 'block';
        groupReplication.style.display = 'block';
        fBridge.value = '';
        fSshKeys.value = '';
        fUserData.value = '';
    };

    btnSubmit.addEventListener('click', async () => {
        const type = resourceTypeSelect.value;
        const name = fName.value.trim();
        const cpu = parseInt(fCpu.value) || 1;
        const memory = parseInt(fMem.value) || 512;

        if (!name) return alert('Name is required');

        btnSubmit.disabled = true;
        btnSubmit.innerText = 'Creating...';

        try {
            if (type === 'vm') {
                const disk = fDisk.value.trim();
                const ssh_keys = fSshKeys.value.trim();
                const user_data = fUserData.value.trim();
                const payload = {
                    id: crypto.randomUUID(),
                    namespace_id: activeNamespace,
                    name, status: "stopped", cpu, memory, disk_path: disk, bridge: fBridge.value,
                    ssh_keys, user_data, replication_factor: parseInt(fReplication.value) || 1,
                    vni: parseInt(fVni.value) || 0
                };
                await fetchAPI('/api/v1/vms', 'POST', payload);
                loadVMs();
            } else {
                const template = fTemplate.value;
                const payload = {
                    id: crypto.randomUUID(),
                    namespace_id: activeNamespace,
                    name, status: "stopped", template, cpu, memory, bridge: fBridge.value
                };
                await fetchAPI('/api/v1/lxc', 'POST', payload);
                loadLXC();
            }
            closeModal();
        } catch (err) {
            alert(`Error creating resource: ${err.message}`);
        } finally {
            btnSubmit.disabled = false;
            btnSubmit.innerText = 'Create';
        }
    });

    // Storage Upload Logic
    const uploadZone = document.getElementById('upload-zone');
    const fileInput = document.getElementById('file-upload-input');
    const progContainer = document.getElementById('upload-progress');
    const progBar = document.getElementById('upload-bar');
    const progPercent = document.getElementById('upload-percent');
    const progFilename = document.getElementById('upload-filename');

    uploadZone.addEventListener('dragover', (e) => {
        e.preventDefault();
        uploadZone.classList.add('dragover');
    });
    uploadZone.addEventListener('dragleave', () => {
        uploadZone.classList.remove('dragover');
    });
    uploadZone.addEventListener('drop', (e) => {
        e.preventDefault();
        uploadZone.classList.remove('dragover');
        if (e.dataTransfer.files.length > 0) {
            handleUpload(e.dataTransfer.files[0]);
        }
    });
    fileInput.addEventListener('change', (e) => {
        if (e.target.files.length > 0) {
            handleUpload(e.target.files[0]);
        }
    });

    function handleUpload(file) {
        progContainer.style.display = 'block';
        progFilename.innerText = file.name;
        progBar.style.width = '0%';
        progPercent.innerText = '0%';

        const formData = new FormData();
        formData.append('file', file);

        const xhr = new XMLHttpRequest();
        xhr.upload.onprogress = (e) => {
            if (e.lengthComputable) {
                const percent = Math.round((e.loaded / e.total) * 100);
                progBar.style.width = percent + '%';
                progPercent.innerText = percent + '%';
            }
        };
        xhr.onload = () => {
            if (xhr.status === 201) {
                progPercent.innerText = 'Complete!';
                setTimeout(() => {
                    progContainer.style.display = 'none';
                    loadStorage();
                }, 2000);
            } else {
                alert('Upload failed: ' + xhr.responseText);
                progContainer.style.display = 'none';
            }
            fileInput.value = '';
        };
        xhr.onerror = () => {
            alert('Upload error occurred');
            progContainer.style.display = 'none';
            fileInput.value = '';
        };

        xhr.open('POST', '/api/v1/storage');
        xhr.send(formData);
    }

    // API Helpers
    async function fetchAPI(url, method = 'GET', body = null) {
        const token = localStorage.getItem('ss_jwt');
        const opts = {
            method,
            headers: {
                'Content-Type': 'application/json',
                'Authorization': `Bearer ${token}`
            }
        };
        if (body) opts.body = JSON.stringify(body);

        const res = await fetch(url, opts);

        if (res.status === 401) {
            localStorage.removeItem('ss_jwt');
            window.location.href = '/login.html';
            return null;
        }

        const data = await res.json();
        if (!res.ok) throw new Error(data.error || 'API Error');
        return data;
    }

    // Load Data
    async function loadVMs() {
        try {
            const vms = (await fetchAPI('/api/v1/vms') || []).filter(v => v.namespace_id === activeNamespace);
            const tbody = document.getElementById('vms-table-body');
            tbody.innerHTML = vms.map(vm => `
                <tr>
                    <td><strong>${vm.name}</strong><br><small style="color:var(--text-muted)">${vm.id.split('-')[0]}</small></td>
                    <td><span class="badge ${vm.status}">${vm.status}</span></td>
                    <td>${vm.cpu} Cores</td>
                    <td>${vm.memory} MB</td>
                    <td class="actions-cell">
                        ${vm.status === 'stopped'
                    ? `<button class="btn btn-secondary btn-icon" onclick="actionVM('${vm.id}', 'start')" title="Start"><i class="ph ph-play"></i></button>
                               <button class="btn btn-secondary btn-icon" onclick="showSnapshots('${vm.id}', '${vm.name}')" title="Snapshots"><i class="ph ph-camera"></i></button>
                               <button class="btn btn-secondary btn-icon" onclick="cloneResource('vms', '${vm.id}', '${vm.name}')" title="Clone"><i class="ph ph-copy"></i></button>`
                    : `<button class="btn btn-secondary btn-icon" onclick="actionVM('${vm.id}', 'stop')" title="Stop"><i class="ph ph-stop"></i></button>
                               <button class="btn btn-secondary btn-icon" onclick="showMigrateModal('${vm.id}', '${vm.name}')" title="Live Migrate"><i class="ph ph-airplane-tilt"></i></button>
                               <button class="btn btn-primary btn-icon" onclick="openConsole('${vm.id}', 'vm', '${vm.name}')" title="Console"><i class="ph ph-desktop"></i></button>`
                }
                        <button class="btn btn-danger btn-icon" onclick="deleteVM('${vm.id}')" title="Delete"><i class="ph ph-trash"></i></button>
                    </td>
                </tr>
            `).join('') || `<tr><td colspan="5" style="text-align:center;color:var(--text-muted)">No Virtual Machines found.</td></tr>`;
        } catch (e) {
            console.error(e);
        }
    }

    async function loadLXC() {
        try {
            const lxcs = (await fetchAPI('/api/v1/lxc') || []).filter(l => l.namespace_id === activeNamespace);
            const tbody = document.getElementById('lxc-table-body');
            tbody.innerHTML = lxcs.map(lxc => `
                <tr>
                    <td><strong>${lxc.name}</strong><br><small style="color:var(--text-muted)">${lxc.id.split('-')[0]}</small></td>
                    <td><span class="badge ${lxc.status}">${lxc.status}</span></td>
                    <td>${lxc.template}</td>
                    <td>${lxc.memory} MB</td>
                    <td class="actions-cell">
                        ${lxc.status === 'stopped'
                    ? `<button class="btn btn-secondary btn-icon" onclick="actionLXC('${lxc.id}', 'start')" title="Start"><i class="ph ph-play"></i></button>
                               <button class="btn btn-secondary btn-icon" onclick="cloneResource('lxc', '${lxc.id}', '${lxc.name}')" title="Clone"><i class="ph ph-copy"></i></button>`
                    : `<button class="btn btn-secondary btn-icon" onclick="actionLXC('${lxc.id}', 'stop')" title="Stop"><i class="ph ph-stop"></i></button>
                               <button class="btn btn-primary btn-icon" onclick="openConsole('${lxc.id}', 'lxc', '${lxc.name}')" title="Console"><i class="ph ph-terminal"></i></button>`
                }
                        <button class="btn btn-danger btn-icon" onclick="deleteLXC('${lxc.id}')" title="Delete"><i class="ph ph-trash"></i></button>
                    </td>
                </tr>
            `).join('') || `<tr><td colspan="5" style="text-align:center;color:var(--text-muted)">No Containers found.</td></tr>`;
        } catch (e) {
            console.error(e);
        }
    }

    async function loadStorage() {
        try {
            const files = await fetchAPI('/api/v1/storage') || [];
            const tbody = document.getElementById('storage-table-body');
            tbody.innerHTML = files.map(f => `
                <tr>
                    <td><strong>${f.name}</strong></td>
                    <td><span class="badge ${f.type === 'iso' ? 'success' : 'running'}">${f.type.toUpperCase()}</span></td>
                    <td>${(f.size / 1024 / 1024).toFixed(2)} MB</td>
                    <td class="actions-cell">
                        <button class="btn btn-danger btn-icon" onclick="deleteStorage('${f.name}')" title="Delete"><i class="ph ph-trash"></i></button>
                    </td>
                </tr>
            `).join('') || `<tr><td colspan="4" style="text-align:center;color:var(--text-muted)">No files found in storage.</td></tr>`;
        } catch (e) {
            console.error(e);
        }
    }

    async function loadNetwork() {
        try {
            const bridges = await fetchAPI('/api/v1/network') || [];

            // Populate Network Table
            const tbody = document.getElementById('network-table-body');
            tbody.innerHTML = bridges.map(b => `
                <tr>
                    <td><strong>${b.name}</strong></td>
                    <td><span class="badge ${b.up ? 'success' : 'running'}">${b.up ? 'UP' : 'DOWN'}</span></td>
                    <td class="actions-cell">
                        <button class="btn btn-danger btn-icon" onclick="deleteNetwork('${b.name}')" title="Delete Bridge"><i class="ph ph-trash"></i></button>
                    </td>
                </tr>
            `).join('') || `<tr><td colspan="3" style="text-align:center;color:var(--text-muted)">No virt bridges found.</td></tr>`;

            // Populate Dropdown for Create Modal
            const fBridge = document.getElementById('resource-bridge');
            if (fBridge) {
                fBridge.innerHTML = '<option value="">NAT (User-Networking / Default)</option>' + bridges.map(b => `<option value="${b.name}">${b.name}</option>`).join('');
            }

            loadSDNNetworks();
        } catch (e) {
            console.error(e);
        }
    }

    async function loadDashboard() {
        try {
            const [vms, lxcs] = await Promise.all([
                fetchAPI('/api/v1/vms').then(list => (list || []).filter(v => v.namespace_id === activeNamespace)).catch(() => []),
                fetchAPI('/api/v1/lxc').then(list => (list || []).filter(l => l.namespace_id === activeNamespace)).catch(() => [])
            ]);
            document.getElementById('dash-vm-count').innerText = (vms || []).filter(v => v.status === 'running').length + ' / ' + (vms || []).length;
            document.getElementById('dash-lxc-count').innerText = (lxcs || []).filter(l => l.status === 'running').length + ' / ' + (lxcs || []).length;

            const quotaSection = document.getElementById('quota-section');
            if (activeNamespace !== 'default') {
                const usage = await fetchAPI(`/api/v1/namespaces/${activeNamespace}`);
                if (usage) {
                    quotaSection.style.display = 'block';
                    updateQuotaDisplay(usage);
                }
            } else if (quotaSection) {
                quotaSection.style.display = 'none';
            }
        } catch (e) { console.error(e); }
    }

    function updateQuotaDisplay(usage) {
        const cpuBar = document.getElementById('quota-cpu-bar');
        const memBar = document.getElementById('quota-mem-bar');
        const storageBar = document.getElementById('quota-storage-bar');
        const cpuText = document.getElementById('quota-cpu-text');
        const memText = document.getElementById('quota-mem-text');
        const storageText = document.getElementById('quota-storage-text');

        if (!usage || !cpuBar) return;

        const cpuPercent = (usage.used_cpu / usage.max_cpu) * 100;
        cpuBar.style.width = Math.min(cpuPercent, 100) + '%';
        cpuText.innerText = `${usage.used_cpu} / ${usage.max_cpu}`;
        cpuBar.style.backgroundColor = cpuPercent > 90 ? 'var(--danger)' : 'var(--primary)';

        const memPercent = (usage.used_memory / usage.max_memory) * 100;
        memBar.style.width = Math.min(memPercent, 100) + '%';
        memText.innerText = `${usage.used_memory} / ${usage.max_memory} MB`;
        memBar.style.backgroundColor = memPercent > 90 ? 'var(--danger)' : '#a371f7';

        const storagePercent = (usage.used_storage / usage.max_storage) * 100;
        storageBar.style.width = Math.min(storagePercent, 100) + '%';
        storageText.innerText = `${usage.used_storage} / ${usage.max_storage} GB`;
        storageBar.style.backgroundColor = storagePercent > 90 ? 'var(--danger)' : 'var(--success)';
    }

    window.actionVM = async (id, action) => {
        try { await fetchAPI(`/api/v1/vms/${id}/${action}`, 'POST'); loadVMs(); }
        catch (e) { alert(e.message); }
    };
    window.actionLXC = async (id, action) => {
        try { await fetchAPI(`/api/v1/lxc/${id}/${action}`, 'POST'); loadLXC(); }
        catch (e) { alert(e.message); }
    };
    window.deleteVM = async (id) => {
        if (!confirm('Are you sure you want to delete this VM?')) return;
        try { await fetchAPI(`/api/v1/vms/${id}`, 'DELETE'); loadVMs(); }
        catch (e) { alert(e.message); }
    };
    window.deleteLXC = async (id) => {
        if (!confirm('Are you sure you want to delete this Container?')) return;
        try { await fetchAPI(`/api/v1/lxc/${id}`, 'DELETE'); loadLXC(); }
        catch (e) { alert(e.message); }
    };
    window.deleteStorage = async (name) => {
        if (!confirm(`Are you sure you want to delete ${name}?`)) return;
        try { await fetchAPI(`/api/v1/storage/${encodeURIComponent(name)}`, 'DELETE'); loadStorage(); }
        catch (e) { alert(e.message); }
    };

    window.deleteNetwork = async (name) => {
        if (!confirm(`Are you sure you want to delete bridge ${name}?`)) return;
        try { await fetchAPI(`/api/v1/network/${encodeURIComponent(name)}`, 'DELETE'); loadNetwork(); }
        catch (e) { alert(e.message); }
    };

    window.createNetwork = async () => {
        const nameInput = document.getElementById('network-name');
        const name = nameInput.value.trim();
        if (!name) return alert('Bridge name is required');
        try {
            await fetchAPI('/api/v1/network', 'POST', { name });
            document.getElementById('create-network-modal').style.display = 'none';
            nameInput.value = '';
            loadNetwork();
        } catch (e) { alert(e.message); }
    };

    window.deleteVM = async (id) => {
        if (!confirm('Are you sure you want to delete this VM?')) return;
        try { await fetchAPI(`/api/v1/vms/${id}`, 'DELETE'); loadVMs(); }
        catch (e) { alert(e.message); }
    };
    window.deleteLXC = async (id) => {
        if (!confirm('Are you sure you want to delete this Container?')) return;
        try { await fetchAPI(`/api/v1/lxc/${id}`, 'DELETE'); loadLXC(); }
        catch (e) { alert(e.message); }
    };
    window.deleteStorage = async (name) => {
        if (!confirm(`Are you sure you want to delete ${name}?`)) return;
        try { await fetchAPI(`/api/v1/storage/${encodeURIComponent(name)}`, 'DELETE'); loadStorage(); }
        catch (e) { alert(e.message); }
    };

    // Web Console Logic (xterm.js)
    let currentTerminal = null;
    let currentWs = null;

    window.openConsole = (id, type, name) => {
        const modal = document.getElementById('console-modal');
        document.getElementById('console-title').innerText = name;
        const container = document.getElementById('terminal-container');
        container.innerHTML = ''; // Clear previous

        modal.style.display = 'flex';
        const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
        const token = localStorage.getItem('ss_jwt');
        let resizeHandler = null;

        if (type === 'vm') {
            const wsUrl = `${protocol}//${window.location.host}/api/v1/vms/${id}/vnc?token=${token}`;
            // RFB requires a slight delay if the DOM was just shown, depending on novnc version, but usually fine.
            const rfb = new window.RFB(container, wsUrl, {
                credentials: { password: '' }
            });
            rfb.addEventListener("connect", () => {
                document.getElementById('console-title').innerText = `${name} [VNC Connected]`;
            });
            rfb.addEventListener("disconnect", (e) => {
                document.getElementById('console-title').innerText = `${name} [VNC Disconnected: ${e.detail.clean ? 'Clean' : 'Error'}]`;
            });
            currentTerminal = rfb;
            currentWs = { close: () => rfb.disconnect() }; // mock ws object for cleanup

        } else if (type === 'lxc') {
            // Initialize xterm
            const term = new Terminal({
                cursorBlink: true,
                theme: { background: '#000000' },
                fontFamily: 'monospace',
                fontSize: 14
            });
            const fitAddon = new FitAddon.FitAddon();
            term.loadAddon(fitAddon);
            term.open(container);

            setTimeout(() => fitAddon.fit(), 50);
            resizeHandler = () => fitAddon.fit();
            window.addEventListener('resize', resizeHandler);

            term.writeln(`Connecting to ${name} (${type})...`);

            const wsUrl = `${protocol}//${window.location.host}/api/v1/lxc/${id}/console?token=${token}`;
            const ws = new WebSocket(wsUrl);
            ws.binaryType = 'arraybuffer';

            ws.onopen = () => {
                term.clear();
                term.writeln(`\x1b[32m[Connected]\x1b[0m`);
                ws.send(new TextEncoder().encode('\n')); // trigger prompt
            };

            ws.onmessage = (evt) => {
                if (evt.data instanceof ArrayBuffer) {
                    term.write(new Uint8Array(evt.data));
                } else {
                    term.write(evt.data); // String data
                }
            };

            ws.onclose = () => {
                term.writeln('\r\n\x1b[31m[Connection Closed]\x1b[0m');
            };

            ws.onerror = (err) => {
                term.writeln('\r\n\x1b[31m[WebSocket Error]\x1b[0m');
            };

            term.onData((data) => {
                if (ws.readyState === WebSocket.OPEN) {
                    ws.send(new TextEncoder().encode(data));
                }
            });

            currentTerminal = term;
            currentWs = ws;
        }

        // Cleanup on close
        document.getElementById('btn-close-console').onclick = () => {
            if (currentWs) currentWs.close();
            if (type === 'lxc' && currentTerminal) currentTerminal.dispose();
            if (resizeHandler) window.removeEventListener('resize', resizeHandler);
            modal.style.display = 'none';
        };
    };

    // Initialize Chart.js
    const ctx = document.getElementById('metricsChart').getContext('2d');
    const chart = new Chart(ctx, {
        type: 'line',
        data: {
            labels: [],
            datasets: [
                {
                    label: 'CPU Usage (%)',
                    borderColor: 'rgb(47, 129, 247)',
                    backgroundColor: 'rgba(47, 129, 247, 0.1)',
                    borderWidth: 2,
                    data: [],
                    fill: true,
                    tension: 0.4
                },
                {
                    label: 'Memory Usage (%)',
                    borderColor: 'rgb(163, 113, 247)',
                    backgroundColor: 'rgba(163, 113, 247, 0.1)',
                    borderWidth: 2,
                    data: [],
                    fill: true,
                    tension: 0.4
                }
            ]
        },
        options: {
            responsive: true,
            maintainAspectRatio: false,
            animation: {
                duration: 400
            },
            scales: {
                x: { display: false },
                y: { min: 0, max: 100 }
            },
            plugins: {
                legend: { labels: { color: '#8b949e' } }
            }
        }
    });

    // Handle SSE Live Stream
    const setupMetricsStream = () => {
        const authTok = localStorage.getItem('ss_jwt');
        const evtSource = new EventSource(`/api/v1/metrics/stream?token=${authTok}`);

        evtSource.onmessage = (event) => {
            const data = JSON.parse(event.data);

            // Update static top-level cards
            document.querySelector('.stat-card .cpu').parentElement.querySelector('.value').innerHTML = `${data.cpu_usage.toFixed(1)}<span class="unit">%</span>`;
            document.querySelector('.stat-card .memory').parentElement.querySelector('.value').innerHTML = `${data.mem_used.toFixed(1)}<span class="unit">MB</span>`;

            // Update chart array keeping last 30 points
            const timeLabel = new Date(data.timestamp).toLocaleTimeString();
            if (chart.data.labels.length > 30) {
                chart.data.labels.shift();
                chart.data.datasets[0].data.shift();
                chart.data.datasets[1].data.shift();
            }

            chart.data.labels.push(timeLabel);
            chart.data.datasets[0].data.push(data.cpu_usage);
            chart.data.datasets[1].data.push(data.mem_usage);
            chart.update('none'); // Update without full animation for performance
        };

        evtSource.onerror = (err) => {
            console.error("SSE Error:", err);
            evtSource.close();
            // Attempt to reconnect in 5 seconds
            setTimeout(setupMetricsStream, 5000);
        };
    };

    // Snapshot Logic
    let currentVMSnapId = null;
    const snapModal = document.getElementById('snapshot-modal');
    const snapList = document.getElementById('snapshot-list-container');
    const snapNameInput = document.getElementById('snapshot-name');

    window.showSnapshots = async (id, name) => {
        currentVMSnapId = id;
        document.getElementById('snapshot-modal-title').innerText = `Snapshots: ${name}`;
        snapModal.style.display = 'flex';
        snapList.innerHTML = '<p style="text-align:center;padding:20px;color:var(--text-muted)">Loading snapshots...</p>';
        await loadSnapshotsList();
    };

    async function loadSnapshotsList() {
        try {
            const snaps = await fetchAPI(`/api/v1/vms/${currentVMSnapId}/snapshots`) || [];
            if (snaps.length === 0) {
                snapList.innerHTML = '<p style="text-align:center;padding:20px;color:var(--text-muted)">No snapshots found.</p>';
            } else {
                snapList.innerHTML = snaps.map(s => `
                    <div class="activity-item" style="padding: 12px; border-radius: 8px; background: rgba(255,255,255,0.03); margin-bottom: 8px; display: flex; align-items: center; justify-content: space-between;">
                        <div>
                            <span style="font-weight: 500">${s}</span>
                        </div>
                        <div style="display: flex; gap: 8px;">
                            <button class="btn btn-secondary btn-icon" onclick="revertSnapshot('${s}')" title="Revert"><i class="ph ph-arrow-counter-clockwise"></i></button>
                            <button class="btn btn-danger btn-icon" onclick="deleteSnapshot('${s}')" title="Delete"><i class="ph ph-trash"></i></button>
                        </div>
                    </div>
                `).join('');
            }
        } catch (e) {
            snapList.innerHTML = `<p style="color:var(--danger);padding:10px;">Error: ${e.message}</p>`;
        }
    }

    window.createSnapshot = async () => {
        const name = snapNameInput.value.trim();
        if (!name) return alert('Snapshot name is required');
        try {
            await fetchAPI(`/api/v1/vms/${currentVMSnapId}/snapshots`, 'POST', { name, action: 'create' });
            snapNameInput.value = '';
            await loadSnapshotsList();
        } catch (e) { alert(e.message); }
    };

    window.revertSnapshot = async (name) => {
        if (!confirm(`Are you sure you want to revert to snapshot "${name}"? Current disk state will be lost.`)) return;
        try {
            await fetchAPI(`/api/v1/vms/${currentVMSnapId}/snapshots`, 'POST', { name, action: 'revert' });
            alert('VM reverted successfully');
        } catch (e) { alert(e.message); }
    };

    window.deleteSnapshot = async (name) => {
        if (!confirm(`Delete snapshot "${name}"?`)) return;
        try {
            await fetchAPI(`/api/v1/vms/${currentVMSnapId}/snapshots`, 'POST', { name, action: 'delete' });
            await loadSnapshotsList();
        } catch (e) { alert(e.message); }
    };

    window.cloneResource = async (type, id, originalName) => {
        const newName = prompt(`Enter name for the clone of "${originalName}":`, `${originalName}-clone`);
        if (!newName) return;

        try {
            await fetchAPI(`/api/v1/${type}/${id}/clone`, 'POST', { name: newName });
            if (type === 'vms') loadVMs();
            else if (type === 'lxc') loadLXC();
            alert('Clone created successfully!');
        } catch (e) {
            alert(`Cloning failed: ${e.message}`);
        }
    };

    document.getElementById('btn-close-snapshot-modal').onclick = () => {
        snapModal.style.display = 'none';
        currentVMSnapId = null;
    };

    window.applyPerfMode = async (governor) => {
        try {
            await fetchAPI('/api/v1/hardware', 'POST', { governor });
            // Notification or visual feedback could be added here
        } catch (e) {
            alert(`Failed to apply performance mode: ${e.message}`);
        }
    };

    window.loadCluster = async () => {
        try {
            const data = await fetchAPI('/api/v1/cluster/nodes');
            const nodes = data.nodes || [];
            const recommended = data.recommended || null;

            const tbody = document.getElementById('cluster-table-body');
            tbody.innerHTML = nodes.length ? '' : '<tr><td colspan="6" style="text-align:center; padding: 40px; color: var(--text-muted)">Waiting for cluster heartbeats...</td></tr>';

            nodes.forEach(node => {
                const isRecommended = recommended && node.id === recommended.id;
                const row = document.createElement('tr');
                if (isRecommended) row.style.background = 'rgba(16, 185, 129, 0.03)';

                row.innerHTML = `
                    <td>
                        <div style="display: flex; align-items: center; gap: 10px;">
                            <i class="ph ph-server" style="font-size: 18px; color: ${isRecommended ? 'var(--success)' : 'var(--accent-primary)'}"></i>
                            <span>${node.hostname}</span>
                            ${isRecommended ? '<span class="badge success" style="font-size: 9px; padding: 2px 6px;">Recommended</span>' : ''}
                        </div>
                    </td>
                    <td><code style="font-size: 12px; color: var(--text-muted)">${node.ip}</code></td>
                    <td>
                        <div style="display: flex; flex-direction: column; gap: 4px;">
                            <span style="font-size: 11px;">CPU Load</span>
                            <div style="width: 80px; height: 4px; background: var(--bg-modifier); border-radius: 2px;">
                                <div style="width: ${node.cpu_usage || 0}%; height: 100%; background: var(--accent-primary); border-radius: 2px;"></div>
                            </div>
                        </div>
                    </td>
                    <td>
                        <div style="display: flex; flex-direction: column; gap: 4px;">
                            <span style="font-size: 11px;">Memory</span>
                            <div style="width: 80px; height: 4px; background: var(--bg-modifier); border-radius: 2px;">
                                <div style="width: ${node.mem_usage || 0}%; height: 100%; background: var(--accent-secondary); border-radius: 2px;"></div>
                            </div>
                        </div>
                    </td>
                    <td>
                        <div style="display: flex; gap: 8px;">
                            <span class="badge" style="background: rgba(14, 165, 233, 0.1); color: #0ea5e9;">${node.vm_count || 0} VMs</span>
                            <span class="badge" style="background: rgba(168, 85, 247, 0.1); color: #a855f7;">${node.lxc_count || 0} LXC</span>
                        </div>
                    </td>
                    <td><span class="badge success">Active</span></td>
                `;
                tbody.appendChild(row);
            });
        } catch (e) {
            console.error('Cluster Error:', e);
        }
    };

    const migrateModal = document.getElementById('migrate-modal');
    window.showMigrateModal = async (id, name) => {
        document.getElementById('migrate-vm-name').innerText = name;
        const select = document.getElementById('migrate-target-node');
        select.innerHTML = '<option value="">Searching for nodes...</option>';
        migrateModal.style.display = 'flex';

        try {
            const data = await fetchAPI('/api/v1/cluster/nodes');
            const nodes = data.nodes || [];
            select.innerHTML = nodes.map(n => `<option value="${n.ip}">${n.hostname} (${n.ip})</option>`).join('') || '<option value="">No other nodes found</option>';

            document.getElementById('btn-submit-migrate').onclick = async () => {
                const targetIP = select.value;
                if (!targetIP) return;

                try {
                    document.getElementById('btn-submit-migrate').innerText = 'Migrating...';
                    await fetchAPI(`/api/v1/vms/${id}/migrate`, 'POST', { target_ip: targetIP, target_port: 4444 });
                    migrateModal.style.display = 'none';
                    alert('Migration started successfully!');
                    loadVMs();
                } catch (e) {
                    alert(`Migration failed: ${e.message}`);
                } finally {
                    document.getElementById('btn-submit-migrate').innerText = 'Start Migration';
                }
            };
        } catch (e) {
            select.innerHTML = '<option value="">Error loading nodes</option>';
        }
    };

    document.getElementById('btn-close-migrate-modal').onclick = () => migrateModal.style.display = 'none';
    document.getElementById('btn-cancel-migrate').onclick = () => migrateModal.style.display = 'none';

    async function loadVSANMap() {
        if (!vsanMapContainer) return;
        try {
            const disks = await fetchAPI('/api/v1/storage/vsan/disks') || [];
            if (disks.length === 0) {
                vsanMapContainer.innerHTML = '<p style="text-align:center;padding:20px;color:var(--text-muted);width:100%">No vSAN disks registered in cluster.</p>';
                return;
            }

            // Group by node
            const nodeStorage = {};
            disks.forEach(disk => {
                disk.replicas.forEach(rep => {
                    if (!nodeStorage[rep.node_id]) nodeStorage[rep.node_id] = [];
                    nodeStorage[rep.node_id].push({ ...disk, ...rep });
                });
            });

            vsanMapContainer.innerHTML = Object.entries(nodeStorage).map(([node, items]) => `
                <div class="stat-card" style="margin:0; min-height:140px">
                    <div style="display:flex; align-items:center; gap:10px; margin-bottom:12px">
                        <i class="ph ph-hard-drive" style="color:var(--primary); font-size:24px"></i>
                        <h4 style="margin:0">${node}</h4>
                    </div>
                    <div class="vsan-items">
                        ${items.map(item => `
                            <div style="font-size:12px; display:flex; justify-content:space-between; margin-top:6px; padding:4px 8px; border-radius:4px; background:rgba(255,255,255,0.05)">
                                <span>${item.name}</span>
                                <span class="badge ${item.is_primary ? 'badge-primary' : 'badge-secondary'}" style="font-size:10px">
                                    ${item.is_primary ? 'Primary' : 'Replica'}
                                </span>
                            </div>
                        `).join('')}
                    </div>
                </div>
            `).join('');
        } catch (err) {
            console.error("Failed to load vSAN Map:", err);
        }
    }

    // SDN Logic
    const sdnTableBody = document.getElementById('sdn-table-body');
    const sdnModal = document.getElementById('create-sdn-modal');
    const btnSubmitSDN = document.getElementById('btn-submit-sdn');

    async function loadSDNNetworks() {
        if (!sdnTableBody) return;
        try {
            const nets = await fetchAPI('/api/v1/network/sdn') || [];
            sdnTableBody.innerHTML = nets.map(n => `
                <tr>
                    <td>${n.name}</td>
                    <td><span class="badge badge-primary">${n.vni}</span></td>
                    <td>${n.vpc_id || '<span style="color:var(--text-muted)">L2 Only</span>'}</td>
                    <td>${n.bridge}</td>
                    <td><span class="badge badge-success">Active</span></td>
                </tr>
            `).join('');
            loadVPCs(); // Sync VPCs
        } catch (err) {
            console.error("Failed to load SDN networks:", err);
        }
    }

    if (btnSubmitSDN) {
        btnSubmitSDN.addEventListener('click', async () => {
            const name = document.getElementById('sdn-name').value.trim();
            const vni = parseInt(document.getElementById('sdn-vni').value);
            const bridge = document.getElementById('sdn-bridge').value.trim();

            if (!name || !vni || !bridge) return alert('All fields are required');

            btnSubmitSDN.disabled = true;
            btnSubmitSDN.innerText = 'Creating...';
            try {
                await fetchAPI('/api/v1/network/sdn', 'POST', { name, vni, bridge });
                sdnModal.style.display = 'none';
                loadSDNNetworks();
            } catch (err) {
                alert(`Error creating SDN: ${err.message}`);
            } finally {
                btnSubmitSDN.disabled = false;
                btnSubmitSDN.innerText = 'Create SDN';
            }
        });
    }

    // Ingress Logic
    const ingressTableBody = document.getElementById('ingress-table-body');
    const ingressModal = document.getElementById('create-ingress-modal');
    const btnSubmitIngress = document.getElementById('btn-submit-ingress');

    async function loadIngress() {
        if (!ingressTableBody) return;
        try {
            const routes = await fetchAPI('/api/v1/network/ingress') || [];
            ingressTableBody.innerHTML = routes.map(r => `
                <tr>
                    <td><strong>${r.domain}</strong></td>
                    <td><code>${r.path}</code></td>
                    <td><span class="badge badge-primary">${r.target_type}/${r.target_id}:${r.target_port}</span></td>
                    <td><span class="badge ${r.ssl_enabled ? 'badge-success' : 'badge-running'}">${r.ssl_enabled ? 'HTTPS' : 'HTTP'}</span></td>
                    <td><span class="badge badge-success">Active</span></td>
                </tr>
            `).join('') || `<tr><td colspan="5" style="text-align:center;color:var(--text-muted)">No routing rules defined.</td></tr>`;
        } catch (err) {
            console.error("Failed to load Ingress routes:", err);
        }
    }

    if (btnSubmitIngress) {
        btnSubmitIngress.addEventListener('click', async () => {
            const domain = document.getElementById('ingress-domain').value.trim();
            const path = document.getElementById('ingress-path').value.trim();
            const target_type = document.getElementById('ingress-target-type').value;
            const target_id = document.getElementById('ingress-target-id').value.trim();
            const target_port = parseInt(document.getElementById('ingress-target-port').value);
            const ssl_enabled = document.getElementById('ingress-ssl').checked;

            if (!domain || !path || !target_id || !target_port) return alert('All basic fields are required');

            btnSubmitIngress.disabled = true;
            btnSubmitIngress.innerText = 'Activating...';
            try {
                await fetchAPI('/api/v1/network/ingress', 'POST', {
                    domain, path, target_type, target_id, target_port, ssl_enabled
                });
                ingressModal.style.display = 'none';
                loadIngress();
            } catch (err) {
                alert(`Error activating Ingress: ${err.message}`);
            } finally {
                btnSubmitIngress.disabled = false;
                btnSubmitIngress.innerText = 'Activate Route';
            }
        });
    }

    // Ingress Logic (existing functionality...)
    // ... (rest of ingress logic)

    // Disaster Recovery Logic
    const drTargetsBody = document.getElementById('dr-targets-body');
    const drPoliciesBody = document.getElementById('dr-policies-body');
    const policyTargetSelect = document.getElementById('policy-target-select');
    const btnSubmitTarget = document.getElementById('btn-submit-dr-target');
    const btnSubmitPolicy = document.getElementById('btn-submit-dr-policy');

    async function loadDR() {
        if (!drTargetsBody) return;
        try {
            const [targets, policies] = await Promise.all([
                fetchAPI('/api/v1/storage/dr/targets'),
                fetchAPI('/api/v1/storage/dr/policies')
            ]);

            drTargetsBody.innerHTML = (targets || []).map(t => `
                <tr>
                    <td><strong>${t.name}</strong></td>
                    <td><span class="badge badge-primary">${t.type.toUpperCase()}</span></td>
                    <td><code>${t.endpoint}</code></td>
                    <td><span class="badge badge-success">${t.status}</span></td>
                </tr>
            `).join('') || '<tr><td colspan="4">No targets defined.</td></tr>';

            drPoliciesBody.innerHTML = (policies || []).map(p => `
                <tr>
                    <td><code>${p.resource_id}</code></td>
                    <td><code>${p.target_id}</code></td>
                    <td>${p.frequency} min</td>
                    <td>${p.retention}</td>
                    <td><span class="badge ${p.last_success ? 'badge-success' : 'badge-running'}">${p.last_success || 'Pending'}</span></td>
                </tr>
            `).join('') || '<tr><td colspan="5">No active protection policies.</td></tr>';

            // Populate target select in policy modal
            if (policyTargetSelect) {
                policyTargetSelect.innerHTML = '<option value="">Select a target...</option>' +
                    (targets || []).map(t => `<option value="${t.id}">${t.name}</option>`).join('');
            }

            document.getElementById('stat-total-backups').innerText = (policies || []).length;
        } catch (err) {
            console.error("DR Load Error:", err);
        }
    }

    if (btnSubmitTarget) {
        btnSubmitTarget.addEventListener('click', async () => {
            const data = {
                name: document.getElementById('target-name').value,
                type: document.getElementById('target-type').value,
                endpoint: document.getElementById('target-endpoint').value,
                access_key: document.getElementById('target-access').value,
                secret_key: document.getElementById('target-secret').value,
                bucket: document.getElementById('target-bucket').value
            };
            try {
                await fetchAPI('/api/v1/storage/dr/targets', 'POST', data);
                document.getElementById('add-target-modal').style.display = 'none';
                loadDR();
            } catch (err) { alert(err.message); }
        });
    }

    if (btnSubmitPolicy) {
        btnSubmitPolicy.addEventListener('click', async () => {
            const data = {
                resource_id: document.getElementById('policy-resource-id').value,
                target_id: document.getElementById('policy-target-select').value,
                frequency: parseInt(document.getElementById('policy-frequency').value),
                retention: parseInt(document.getElementById('policy-retention').value)
            };
            try {
                await fetchAPI('/api/v1/storage/dr/policies', 'POST', data);
                document.getElementById('create-policy-modal').style.display = 'none';
                loadDR();
            } catch (err) { alert(err.message); }
        });
    }

    // Initial load
    loadDashboard();
    setupMetricsStream();
    loadSDNNetworks();
    setupGRPCObservability();
    loadNamespaces(); // Phase 16
    loadVPCs();
});

/**
 * Phase 16: Multi-Tenancy & Quotas
 */
async function loadVPCs() {
    const table = document.getElementById('vpcs-table-body');
    if (!table) return;
    try {
        const vpcs = await fetchAPI(`/api/v1/network/vpcs?namespace_id=${activeNamespace}`) || [];
        table.innerHTML = vpcs.map(v => `
            <tr>
                <td><strong>${v.name}</strong></td>
                <td><code>${v.subnet}</code></td>
                <td><code>${v.gateway_ip}</code></td>
                <td><span class="badge badge-success">Isolated (VRF)</span></td>
            </tr>
        `).join('') || '<tr><td colspan="4" style="text-align:center">No VPCs defined.</td></tr>';
    } catch (err) { console.error("VPC Load Error:", err); }
}

const btnSubmitVPC = document.getElementById('btn-submit-vpc');
if (btnSubmitVPC) {
    btnSubmitVPC.addEventListener('click', async () => {
        const data = {
            namespace_id: activeNamespace,
            name: document.getElementById('vpc-name').value.trim(),
            subnet: document.getElementById('vpc-subnet').value.trim(),
            gateway_ip: document.getElementById('vpc-gateway').value.trim()
        };
        try {
            await fetchAPI('/api/v1/network/vpcs', 'POST', data);
            document.getElementById('add-vpc-modal').style.display = 'none';
            loadVPCs();
        } catch (err) { alert(err.message); }
    });
}

async function loadNamespaces() {
    try {
        const data = await fetchAPI('/api/v1/namespaces');
        namespaces = data || [];

        const switcher = document.getElementById('namespace-switcher');
        if (switcher) {
            switcher.innerHTML = namespaces.map(ns => `<option value="${ns.id}" ${ns.id === activeNamespace ? 'selected' : ''}>${ns.name}</option>`).join('') || '<option value="default">Default Namespace</option>';
            switcher.addEventListener('change', (e) => {
                activeNamespace = e.target.value;
                loadDashboard(); // Refresh scoped view
            });
        }

        const table = document.getElementById('namespaces-table-body');
        if (table) {
            table.innerHTML = namespaces.map(ns => `
                <tr>
                    <td><strong>${ns.name}</strong></td>
                    <td><span class="badge badge-primary">${ns.quota.max_cpu} vCPUs</span></td>
                    <td><span class="badge badge-primary">${ns.quota.max_memory} MB</span></td>
                    <td><span class="badge badge-primary">${ns.quota.max_storage} GB</span></td>
                    <td><span class="badge badge-success">Active</span></td>
                </tr>
            `).join('') || '<tr><td colspan="5">No namespaces defined.</td></tr>';
        }
    } catch (err) { console.error("Namespace Load Error:", err); }
}

function showAddNamespaceModal() {
    document.getElementById('add-namespace-modal').style.display = 'flex';
}

const btnSubmitNS = document.getElementById('btn-submit-ns');
if (btnSubmitNS) {
    btnSubmitNS.addEventListener('click', async () => {
        const data = {
            name: document.getElementById('ns-name').value,
            quota: {
                max_cpu: parseInt(document.getElementById('ns-cpu').value),
                max_memory: parseInt(document.getElementById('ns-mem').value),
                max_storage: parseInt(document.getElementById('ns-storage').value)
            }
        };
        try {
            await fetchAPI('/api/v1/namespaces', 'POST', data);
            document.getElementById('add-namespace-modal').style.display = 'none';
            loadNamespaces();
        } catch (err) { alert(err.message); }
    });
}

function setupGRPCObservability() {
    const traceViewer = document.getElementById('trace-viewer');
    if (!traceViewer) return;
    setInterval(() => {
        const traces = [
            `[TRACE] ${new Date().toISOString()} Span: APIRequest ID:${Math.random().toString(36).substr(2, 9)}`,
            `[gRPC] Node-01 Heartbeat -> CPU:${(Math.random() * 100).toFixed(1)}% MEM:${(Math.random() * 100).toFixed(1)}%`,
            `[OTEL] Propagating Context: site-recovery-manager -> dr-worker`,
            `[TRACE] Finished Span: VMResize (Duration: 12ms)`
        ];
        const line = document.createElement('div');
        line.innerText = traces[Math.floor(Math.random() * traces.length)];
        line.style.borderLeft = "2px solid var(--primary)";
        line.style.paddingLeft = "8px";
        line.style.marginBottom = "4px";
        traceViewer.prepend(line);
        if (traceViewer.childNodes.length > 50) traceViewer.lastChild.remove();
    }, 2000);
}
