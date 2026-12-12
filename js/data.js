let cloudRevision = null;
let cloudSaveQueue = Promise.resolve();

        async function forceRefreshData() {
            if(!currentUser) return;
            if(currentUser.isDebug) { location.reload(); return; }
            showLoading('正在从云端拉取最新数据...');
            try {
                const { data, error } = await db.from('leader_data').select('*').eq('user_id', currentUser.id).single();
                if(error) throw error;
                if(data) {
                    cloudRevision = Number(data.revision || 1);
                    groupData = data.group_data || [];
                    imageUrlData = data.image_data || {};
                    document.getElementById('settingQueryKey').value = data.query_key || '';
                    saveDataLocalOnly(); updateBatchDatalist();
                    let activeTabBtn = document.querySelector('.tab-active');
                    if(activeTabBtn) { switchTab(activeTabBtn.id.replace('tab-', '')); }
                    updateSyncStatus('saved');
                }
            } catch(e) { console.error(e); showToast('刷新拉取失败，请检查网络！', 'error'); }
            finally { hideLoading(); }
        }

        let saveTimeout = null;
        async function syncToCloud(saveGroup = true, saveImage = true) {
            if(!currentUser) return;
            if(currentUser.isDebug) { saveDataLocalOnly(); updateSyncStatus('saved'); return; }
            updateSyncStatus('saving');
            clearTimeout(saveTimeout);
            saveTimeout = setTimeout(() => {
                saveTimeout = null;
                cloudSaveQueue = cloudSaveQueue.then(async () => {
                    // 在队列真正执行时再取快照，避免排队期间旧快照覆盖刚完成的导入。
                    const groupSnapshot = saveGroup ? JSON.parse(JSON.stringify(groupData)) : null;
                    const imageSnapshot = saveImage ? JSON.parse(JSON.stringify(imageUrlData)) : null;
                    const { data, error } = await db.rpc('leader_save_data', {
                        p_group_data: groupSnapshot,
                        p_image_data: imageSnapshot,
                        p_save_group: saveGroup,
                        p_save_image: saveImage,
                        p_expected_revision: cloudRevision
                    });
                    if(error) throw error;
                    if(data && data.revision) cloudRevision = Number(data.revision);
                    updateSyncStatus('saved');
                }).catch(e => {
                    console.error('云端保存失败:', e);
                    updateSyncStatus('error');
                    showToast(e.message || '云端保存失败，请刷新后重试。', 'error');
                });
            }, 700);
        }


        // 批量导入使用立即保存，确保成功提示出现前云端写入已经完成。
        async function syncToCloudImmediately(saveGroup = true, saveImage = true) {
            if(!currentUser) return false;
            if(currentUser.isDebug) { saveDataLocalOnly(); updateSyncStatus('saved'); return true; }
            clearTimeout(saveTimeout);
            saveTimeout = null;
            updateSyncStatus('saving');
            const groupSnapshot = saveGroup ? JSON.parse(JSON.stringify(groupData)) : null;
            const imageSnapshot = saveImage ? JSON.parse(JSON.stringify(imageUrlData)) : null;
            const saveTask = cloudSaveQueue.then(async () => {
                const { data, error } = await db.rpc('leader_save_data', {
                    p_group_data: groupSnapshot,
                    p_image_data: imageSnapshot,
                    p_save_group: saveGroup,
                    p_save_image: saveImage,
                    p_expected_revision: cloudRevision
                });
                if(error) throw error;
                if(!data || data.success !== true || !Number.isFinite(Number(data.revision))) {
                    throw new Error('数据库未确认保存结果');
                }
                cloudRevision = Number(data.revision);
                updateSyncStatus('saved');
                return true;
            }).catch(e => {
                console.error('云端保存失败:', e);
                updateSyncStatus('error');
                showToast(e.message || '云端保存失败，请刷新后重试。', 'error');
                return false;
            });
            cloudSaveQueue = saveTask.then(() => undefined);
            return await saveTask;
        }


        // 批量导入使用数据库追加式 RPC，避免整份订单数组被旧页面状态覆盖。
        async function syncImportedOrdersImmediately(records) {
            if(!currentUser || currentUser.isDebug) return { success: false };
            if(!Array.isArray(records) || records.length < 1) return { success: false };
            updateSyncStatus('saving');
            const saveTask = cloudSaveQueue.then(async () => {
                const { data, error } = await db.rpc('leader_import_orders', {
                    p_new_records: records,
                    p_expected_revision: cloudRevision
                });
                if(error) throw error;
                if(!data || data.success !== true ||
                   Number(data.inserted_count) !== records.length ||
                   !Number.isFinite(Number(data.revision))) {
                    throw new Error('数据库确认的导入数量与提交数量不一致');
                }
                cloudRevision = Number(data.revision);
                updateSyncStatus('saved');
                return data;
            }).catch(e => {
                console.error('批量导入云端保存失败:', e);
                updateSyncStatus('error');
                showToast(e.message || '批量导入云端保存失败，请刷新后重试。', 'error');
                return { success: false };
            });
            cloudSaveQueue = saveTask.then(() => undefined);
            return await saveTask;
        }


        function mergeReqs(key, cloudImgData) {
            let localReqs = JSON.parse(imageUrlData[key] || '[]');
            let cloudReqs = JSON.parse(cloudImgData[key] || '[]');
            let localIds = new Set(localReqs.map(r => r.id));
            let newFromCloud = cloudReqs.filter(r => !localIds.has(r.id) && !dismissedReqIds.has(r.id));
            if(newFromCloud.length > 0) {
                localReqs.push(...newFromCloud);
                imageUrlData[key] = JSON.stringify(localReqs);
            }
        }


        function saveDataLocalOnly() { localStorage.setItem('groupData_V4', JSON.stringify(groupData)); localStorage.setItem('imageUrlData_V1', JSON.stringify(imageUrlData)); }
        function saveData() { saveDataLocalOnly(); updateBatchDatalist(); syncToCloud(true, true); }
        function saveImageUrlData() { saveDataLocalOnly(); syncToCloud(false, true); }


        function updateBatchDatalist() {
            const datalist = document.getElementById('batchOptions'); datalist.innerHTML = '';
            [...new Set(groupData.map(i => i.batch))].filter(b => b).forEach(b => { let option = document.createElement('option'); option.value = b; datalist.appendChild(option); });
        }
